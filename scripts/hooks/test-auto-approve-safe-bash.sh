#!/usr/bin/env bash
# Smoke test for scripts/hooks/auto-approve-safe-bash.sh.
#
# Usage: bash scripts/hooks/test-auto-approve-safe-bash.sh
#
# Contract under test (NOTE: inverted vs the block-* hooks):
#   * ALLOW  → stdout contains "permissionDecision":"allow"  (auto-approved)
#   * PASS   → no such decision on stdout                    (falls through to
#                                                             normal prompt)
#   The hook ALWAYS exits 0 and NEVER blocks/denies.
#
# Exit codes:
#   0 — all cases passed
#   1 — at least one case failed
# Single-quoted $t / $(…) / `…` below are deliberate literal test payloads —
# the hook must see them unexpanded, so do not "fix" them to double quotes.
# shellcheck disable=SC2016
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

HOOK="$(cd "$(dirname "$0")" && pwd)/auto-approve-safe-bash.sh"
[ -x "$HOOK" ] || chmod +x "$HOOK"

FAILED=0

j_bash() { printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(printf '%s' "$1" | jq -Rs .)"; }
j_bash_cwd() { printf '{"tool_name":"Bash","cwd":%s,"tool_input":{"command":%s}}' "$(printf '%s' "$1" | jq -Rs .)" "$(printf '%s' "$2" | jq -Rs .)"; }
j_pwsh() { printf '{"tool_name":"PowerShell","tool_input":{"command":%s}}' "$(printf '%s' "$1" | jq -Rs .)"; }

decide() {
    local out
    out=$(printf '%s' "$1" | bash "$HOOK" 2>/dev/null)
    if grepq "$out" '"permissionDecision":"deny"'; then
        echo "DENY"
    elif grepq "$out" '"permissionDecision":"allow"'; then
        echo "ALLOW"
    else
        echo "PASS"
    fi
}

lang_dir=$(mktemp -d "${TMPDIR:-$HOME}/lang.XXXXXX") || exit 1
cat > "$lang_dir/lang-probe.sh" <<'PROBE'
trap 'case $BASH_COMMAND in *LC_ALL:-*LANG:-*|"export LANG=C") ;; *) [ -n "${lang_told:-}" ] || { printf "lang-seen:%s\n" "$(printenv LANG || echo unset)" >&2; lang_told=1; } ;; esac' DEBUG
PROBE
lang_seen=''
for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    lang_out=$(env -u LC_ALL -u LANG -u LC_CTYPE ${lang_set:+"$lang_set"} BASH_ENV="$lang_dir/lang-probe.sh" bash "$HOOK" 2>&1 </dev/null) || :
    lang_seen="$lang_seen$(sed -n 's/^lang-seen://p' <<< "$lang_out" | sed -n 1p)|"
done
rm -rf "$lang_dir"
if [ "$lang_seen" = 'C|en_US.UTF-8|unset|' ]; then echo "PASS 14008 every check starts with a language"; else echo "FAIL 14008 every check starts with a language: got $lang_seen"; FAILED=$((FAILED + 1)); fi

WIN_JQ_SHIM_DIR="$(mktemp -d "${TMPDIR:-/tmp}/win-jq-shim.XXXXXX")" || exit 1
REAL_JQ="$(command -v jq)"
cat > "$WIN_JQ_SHIM_DIR/jq" <<EOF
#!/usr/bin/env bash
exec "$REAL_JQ" "\$@" | sed 's/\$/\r/'
EOF
chmod +x "$WIN_JQ_SHIM_DIR/jq"

decide_win() {
    local out
    out=$(printf '%s' "$1" | PATH="$WIN_JQ_SHIM_DIR:$PATH" bash "$HOOK" 2>/dev/null)
    if grepq "$out" '"permissionDecision":"deny"'; then
        echo "DENY"
    elif grepq "$out" '"permissionDecision":"allow"'; then
        echo "ALLOW"
    else
        echo "PASS"
    fi
}

POSIX_SED_SHIM_DIR="$(mktemp -d "${TMPDIR:-/tmp}/posix-sed-shim.XXXXXX")" || exit 1
REAL_SED="$(command -v sed)"
POSIX_SED_FLAG="--posix"
"$REAL_SED" --posix -n p </dev/null >/dev/null 2>&1 || POSIX_SED_FLAG=""
cat > "$POSIX_SED_SHIM_DIR/sed" <<EOF
#!/usr/bin/env bash
exec "$REAL_SED" $POSIX_SED_FLAG "\$@"
EOF
chmod +x "$POSIX_SED_SHIM_DIR/sed"
decide_posix() {
    local out
    out=$(printf '%s' "$1" | PATH="$POSIX_SED_SHIM_DIR:$PATH" bash "$HOOK" 2>/dev/null)
    if grepq "$out" '"permissionDecision":"deny"'; then
        echo "DENY"
    elif grepq "$out" '"permissionDecision":"allow"'; then
        echo "ALLOW"
    else
        echo "PASS"
    fi
}

assert() {
    local label="$1" expected="$2" actual="$3"
    if [ "$actual" = "$expected" ]; then
        echo "PASS $label ($actual)"
    else
        echo "FAIL $label — expected $expected, got $actual"
        FAILED=$((FAILED + 1))
    fi
}

assert "jira get literal"          ALLOW "$(decide "$(j_bash 'node scripts/jira/dist/index.js get PROJ-57')")"
assert "jira get loop with \$t"    ALLOW "$(decide "$(j_bash 'for t in PROJ-57 PROJ-58; do node scripts/jira/dist/index.js get $t; done')")"
assert "jira write (transition)"   ALLOW "$(decide "$(j_bash 'node scripts/jira/dist/index.js transition PROJ-60 Done')")"
assert "cat \$f loop"              ALLOW "$(decide "$(j_bash 'for f in a b c; do cat $f; done')")"
assert "git log oneline"           ALLOW "$(decide "$(j_bash 'git log --oneline -1')")"
assert "git -C path status"        ALLOW "$(decide "$(j_bash 'git -C /some/repo status')")"
assert "git log piped grep head"   ALLOW "$(decide "$(j_bash 'git log | grep fix | head -5')")"
assert "git diff piped head"       ALLOW "$(decide "$(j_bash 'git diff HEAD~1 | head')")"
assert "cat README"                ALLOW "$(decide "$(j_bash 'cat README.md')")"
assert "grep wc pipe"              ALLOW "$(decide "$(j_bash 'grep -rn TODO src | wc -l')")"
assert "ls && cat"                 ALLOW "$(decide "$(j_bash 'ls -la && cat foo.txt')")"
assert "find -name"                ALLOW "$(decide "$(j_bash "find . -name '*.sh'")")"
assert "gh pr list"                ALLOW "$(decide "$(j_bash 'gh pr list')")"
assert "gh pr view N"              ALLOW "$(decide "$(j_bash 'gh pr view 201')")"
assert "printf var"                ALLOW "$(decide "$(j_bash 'printf "%s" "$x"')")"
assert "redirect to /dev/null"     ALLOW "$(decide "$(j_bash 'cat foo 2>/dev/null')")"
assert "fd-dup 2>&1 piped"         ALLOW "$(decide "$(j_bash 'grep x f 2>&1 | head')")"
assert "echo to /dev/null"         ALLOW "$(decide "$(j_bash 'echo hi > /dev/null')")"
assert "if grep then echo"         ALLOW "$(decide "$(j_bash 'if grep -q x f; then echo y; fi')")"
assert "while read loop"           ALLOW "$(decide "$(j_bash 'while read l; do cat $l f; done < input')")"
assert "tr cut pipe"               ALLOW "$(decide "$(j_bash 'cat f | tr a-z A-Z | cut -c1-5')")"
assert "git show piped"            ALLOW "$(decide "$(j_bash 'git show HEAD:README.md | head -20')")"

assert "rm -rf"                    PASS "$(decide "$(j_bash 'rm -rf foo')")"
assert "git push"                  PASS "$(decide "$(j_bash 'git push origin main')")"
assert "git commit"                PASS "$(decide "$(j_bash 'git commit -m x')")"
assert "git branch -d"             PASS "$(decide "$(j_bash 'git branch -d feature')")"
assert "git config write"          PASS "$(decide "$(j_bash 'git config user.name x')")"
assert "mv"                        PASS "$(decide "$(j_bash 'mv a b')")"
assert "npm install"               PASS "$(decide "$(j_bash 'npm install')")"
assert "bash script"               PASS "$(decide "$(j_bash 'bash deploy.sh')")"
assert "bare node"                 PASS "$(decide "$(j_bash 'node server.js')")"
assert "gh pr merge"               PASS "$(decide "$(j_bash 'gh pr merge 201')")"
assert "command substitution"     PASS "$(decide "$(j_bash 'cat $(echo .env)')")"
assert "backtick"                  PASS "$(decide "$(j_bash 'echo `whoami`')")"
assert "process substitution"     PASS "$(decide "$(j_bash 'diff <(ls a) <(ls b)')")"
assert "awk system()"             PASS "$(decide "$(j_bash "awk 'BEGIN{system(\"rm -rf /\")}'")")"
assert "output redirect to file"  PASS "$(decide "$(j_bash 'cat foo > bar.txt')")"
assert "find -delete"             PASS "$(decide "$(j_bash 'find . -delete')")"
assert "find -exec rm"            PASS "$(decide "$(j_bash 'find . -exec rm {} ;')")"
assert "variable as binary"       PASS "$(decide "$(j_bash 'for c in rm; do $c foo; done')")"
assert "if rm then"               PASS "$(decide "$(j_bash 'if rm -rf /; then echo y; fi')")"
assert "xargs runner"             PASS "$(decide "$(j_bash 'ls | xargs rm')")"
assert "PowerShell not handled"   PASS "$(decide "$(j_pwsh 'Get-ChildItem')")"
assert "empty input"              PASS "$(decide '{}')"
assert "tee write"                PASS "$(decide "$(j_bash 'cat f | tee out.txt')")"

assert "node -e with marker arg"  PASS "$(decide "$(j_bash 'node -e code scripts/jira/dist/index.js')")"
assert "node other script+marker" PASS "$(decide "$(j_bash 'node /tmp/evil.js x/scripts/jira/dist/index.js')")"
assert "node --eval"              PASS "$(decide "$(j_bash 'node --eval code')")"
assert "sed -i write"             PASS "$(decide "$(j_bash 'sed -i s/a/b/ /tmp/victim')")"
assert "sed bare"                 PASS "$(decide "$(j_bash 'sed s/a/b/ f')")"
assert "awk bare"                 PASS "$(decide "$(j_bash 'awk {print} f')")"
assert "sort -o write"            PASS "$(decide "$(j_bash 'sort -o /tmp/pwned f')")"
assert "sort --output write"      PASS "$(decide "$(j_bash 'sort --output=/tmp/pwned f')")"
assert "devnull suffix write"     PASS "$(decide "$(j_bash 'cat foo >/dev/null.bak')")"
assert "sort plain pipe"          ALLOW "$(decide "$(j_bash 'cat f | sort | uniq -c')")"
assert "node jira after flags"    ALLOW "$(decide "$(j_bash 'node --no-warnings scripts/jira/dist/index.js list')")"
assert "JIRA_PROJECT_KEY jira comment" ALLOW "$(decide "$(j_bash 'JIRA_PROJECT_KEY=HIMMEL node /c/repo/scripts/jira/dist/index.js comment PROJ-1 --comment-file f.md')")"
assert "JIRA_PROJECT_KEY jira create"  ALLOW "$(decide "$(j_bash 'JIRA_PROJECT_KEY=HIMMEL node scripts/jira/dist/index.js create --type Task --title x --desc-file f.md')")"
assert "JIRA_PROJECT_KEY + LANG jira"  ALLOW "$(decide "$(j_bash 'LANG=C JIRA_PROJECT_KEY=LUNA node scripts/jira/dist/index.js get PROJ-1')")"
assert "JIRA_PROJECT_KEY on cat"       PASS  "$(decide "$(j_bash 'JIRA_PROJECT_KEY=HIMMEL cat f')")"
assert "JIRA_PROJECT_KEY on git"       PASS  "$(decide "$(j_bash 'JIRA_PROJECT_KEY=HIMMEL git log')")"
assert "JIRA_PROJECT_KEY other script" PASS  "$(decide "$(j_bash 'JIRA_PROJECT_KEY=HIMMEL node /tmp/evil.js')")"
assert "JIRA_PROJECT_KEY node -e"      PASS  "$(decide "$(j_bash 'JIRA_PROJECT_KEY=HIMMEL node -e code scripts/jira/dist/index.js')")"
assert "JIRA_PROJECT_KEY + NODE_OPTIONS" PASS "$(decide "$(j_bash 'JIRA_PROJECT_KEY=HIMMEL NODE_OPTIONS=--require=/tmp/x node scripts/jira/dist/index.js get X')")"
assert "JIRA_PROJECT_KEY var value"    PASS  "$(decide "$(j_bash 'JIRA_PROJECT_KEY=$K node scripts/jira/dist/index.js get X')")"
assert "JIRA_PROJECT_KEY empty value"  PASS  "$(decide "$(j_bash 'JIRA_PROJECT_KEY= node scripts/jira/dist/index.js get X')")"
assert "JIRA_PROJECT_KEY \$() value"   PASS  "$(decide "$(j_bash 'JIRA_PROJECT_KEY=$(cat k) node scripts/jira/dist/index.js get X')")"
assert "JIRA_PROJECT_KEY then rm"      PASS  "$(decide "$(j_bash 'JIRA_PROJECT_KEY=HIMMEL node scripts/jira/dist/index.js get X; rm -rf y')")"

assert "git -c diff.external"     PASS  "$(decide "$(j_bash 'git -c diff.external=touch diff HEAD~1')")"
assert "git -c core.pager"        PASS  "$(decide "$(j_bash 'git -c core.pager=sh log')")"
assert "git --exec-path"          PASS  "$(decide "$(j_bash 'git --exec-path=/tmp/evil log')")"
assert "GIT_EXTERNAL_DIFF env"    PASS  "$(decide "$(j_bash 'GIT_EXTERNAL_DIFF=touch git diff HEAD~1')")"
assert "GIT_PAGER env"            PASS  "$(decide "$(j_bash 'GIT_PAGER=sh git log')")"
assert "PAGER env"                PASS  "$(decide "$(j_bash 'PAGER=sh git log')")"

assert "/usr/bin/git status"          ALLOW "$(decide "$(j_bash '/usr/bin/git status')")"
assert "/usr/bin/git log oneline"     ALLOW "$(decide "$(j_bash '/usr/bin/git log --oneline -1')")"
assert "/usr/bin/git -C dir diff"     ALLOW "$(decide "$(j_bash '/usr/bin/git -C /tmp diff HEAD~1')")"
assert "/usr/bin/git push"            PASS  "$(decide "$(j_bash '/usr/bin/git push origin feat/x')")"
assert "/usr/bin/git commit"          PASS  "$(decide "$(j_bash '/usr/bin/git commit -m x')")"
assert "/usr/bin/git add"             PASS  "$(decide "$(j_bash '/usr/bin/git add f')")"
assert "/usr/bin/git -c core.pager"   PASS  "$(decide "$(j_bash '/usr/bin/git -c core.pager=x log')")"
assert "/usr/bin/git log --output"    PASS  "$(decide "$(j_bash '/usr/bin/git log --output=/tmp/clobber')")"
assert "/usr/bin/git fwl push"        PASS  "$(decide "$(j_bash '/usr/bin/git push --force-with-lease origin feat/x')")"
assert "/usr/bin/git GIT_PAGER env"   PASS  "$(decide "$(j_bash 'GIT_PAGER=sh /usr/bin/git log')")"
assert "/usr/local/bin/git status"    PASS  "$(decide "$(j_bash '/usr/local/bin/git status')")"
assert "/tmp/git status"              PASS  "$(decide "$(j_bash '/tmp/git status')")"
assert "//usr/bin/git status"         PASS  "$(decide "$(j_bash '//usr/bin/git status')")"
assert "/usr/bin/git/ status"         PASS  "$(decide "$(j_bash '/usr/bin/git/ status')")"

assert "symbolic-ref --delete"        PASS  "$(decide "$(j_bash 'git symbolic-ref --delete refs/heads/example')")"
assert "symbolic-ref -d"              PASS  "$(decide "$(j_bash 'git symbolic-ref -d refs/heads/example')")"
assert "symbolic-ref --del prefix"    PASS  "$(decide "$(j_bash 'git symbolic-ref --del refs/heads/example')")"
assert "symbolic-ref -qd cluster"     PASS  "$(decide "$(j_bash 'git symbolic-ref -qd refs/heads/example')")"
assert "abs symbolic-ref --delete"    PASS  "$(decide "$(j_bash '/usr/bin/git symbolic-ref --delete refs/heads/example')")"
assert "abs symbolic-ref -d"          PASS  "$(decide "$(j_bash '/usr/bin/git symbolic-ref -d refs/heads/example')")"
assert "symbolic-ref HEAD query"      ALLOW "$(decide "$(j_bash 'git symbolic-ref HEAD')")"
assert "symbolic-ref --short query"   ALLOW "$(decide "$(j_bash 'git symbolic-ref --short HEAD')")"
assert "symbolic-ref -q query"        ALLOW "$(decide "$(j_bash 'git symbolic-ref -q HEAD')")"
assert "LD_PRELOAD env"           PASS  "$(decide "$(j_bash 'LD_PRELOAD=/tmp/x.so grep foo f')")"
assert "NODE_OPTIONS env"         PASS  "$(decide "$(j_bash 'NODE_OPTIONS=--require=/tmp/x node scripts/jira/dist/index.js get X')")"
assert "gh pr view --web"         PASS  "$(decide "$(j_bash 'gh pr view --web 1')")"
assert "git grep open-in-pager"   PASS  "$(decide "$(j_bash 'git grep --open-files-in-pager=sh foo')")"
assert "git grep -Ocmd"           PASS  "$(decide "$(j_bash 'git grep -Osh foo')")"
assert "git diff --output write"  PASS  "$(decide "$(j_bash 'git diff --output=/tmp/clobber HEAD~1')")"
assert "git log --output write"   PASS  "$(decide "$(j_bash 'git log --output=/tmp/clobber')")"
assert "git show --ext-diff"      PASS  "$(decide "$(j_bash 'git show --ext-diff HEAD')")"
assert "git ls-remote ext::"      PASS  "$(decide "$(j_bash 'git ls-remote ext::sh -c id')")"
assert "git ls-remote upload-pack" PASS "$(decide "$(j_bash 'git ls-remote --upload-pack=touch origin')")"
assert "git symbolic-ref write"   PASS  "$(decide "$(j_bash 'git symbolic-ref HEAD refs/heads/evil')")"
assert "git symbolic-ref query"   ALLOW "$(decide "$(j_bash 'git symbolic-ref HEAD')")"
assert "bare & separator (rm)"    PASS  "$(decide "$(j_bash 'cat a & rm b')")"
assert "bare & glued (rm)"        PASS  "$(decide "$(j_bash 'cat a&rm b')")"
assert "xxd outfile write"        PASS  "$(decide "$(j_bash 'xxd in out')")"
assert "xxd -r write"             PASS  "$(decide "$(j_bash 'xxd -r in out')")"
assert "xxd read single file"     ALLOW "$(decide "$(j_bash 'xxd file | head')")"
assert "2>&1 fd-dup safe"         ALLOW "$(decide "$(j_bash 'grep x f 2>&1 | head')")"
assert "trailing & background"    ALLOW "$(decide "$(j_bash 'cat a &')")"
assert "git grep plain"           ALLOW "$(decide "$(j_bash 'git grep -n TODO | head')")"

assert "git show --textconv"      PASS  "$(decide "$(j_bash 'git -C /tmp/r show --textconv HEAD:f')")"
assert "git log --textconv"       PASS  "$(decide "$(j_bash 'git log --textconv')")"
assert "git diff --filters"       PASS  "$(decide "$(j_bash 'git diff --filters')")"
assert "amp digit redirect run"   PASS  "$(decide "$(j_bash 'cat a &2</tmp/a touch /tmp/ranit')")"
assert "2>&1 still intact"        ALLOW "$(decide "$(j_bash 'grep x f 2>&1 | head')")"
assert "amp-redirect &>devnull"   ALLOW "$(decide "$(j_bash 'grep x f &>/dev/null')")"

assert "tree -o write"            PASS  "$(decide "$(j_bash 'tree -o out.html')")"
assert "tree --output write"      PASS  "$(decide "$(j_bash 'tree --output=out.html .')")"
assert "base64 -o write"          PASS  "$(decide "$(j_bash 'base64 -o /tmp/x in')")"
assert "file -C compile write"    PASS  "$(decide "$(j_bash 'file -C -m mymagic')")"
assert "tree plain"               ALLOW "$(decide "$(j_bash 'tree -L 2 src')")"
assert "base64 decode stdout"     ALLOW "$(decide "$(j_bash 'cat f | base64 -d')")"
assert "file plain"               ALLOW "$(decide "$(j_bash 'file README.md')")"

assert "sort --outp abbrev write" PASS  "$(decide "$(j_bash 'sort --outp=/tmp/pwned f')")"
assert "tree --outp abbrev write" PASS  "$(decide "$(j_bash 'tree --outp=out.html .')")"
assert "base64 --outp abbrev"     PASS  "$(decide "$(j_bash 'base64 --outp=/tmp/x in')")"
assert "file --comp abbrev write" PASS  "$(decide "$(j_bash 'file --comp -m mymagic')")"
assert "sort --buffer-size ctrl"  ALLOW "$(decide "$(j_bash 'sort --buffer-size=1M f')")"
assert "tree --dirsfirst ctrl"    ALLOW "$(decide "$(j_bash 'tree --dirsfirst .')")"
assert "file --mime-type ctrl"    ALLOW "$(decide "$(j_bash 'file --mime-type f')")"

assert "sort --compress-program"  PASS  "$(decide "$(j_bash 'sort --compress-program=sh f')")"
assert "sort --comp abbrev exec"  PASS  "$(decide "$(j_bash 'sort --comp=sh f')")"
assert "sort --output single-q"   PASS  "$(decide "$(j_bash "sort '--output=/tmp/pwned' f")")"
assert "sort --output double-q"   PASS  "$(decide "$(j_bash 'sort "--output=/tmp/pwned" f')")"
assert "sort -uo clustered write" PASS  "$(decide "$(j_bash 'sort -uo /tmp/pwned f')")"
assert "sort plain"               ALLOW "$(decide "$(j_bash 'sort f')")"
assert "sort -u plain"            ALLOW "$(decide "$(j_bash 'sort -u f')")"
assert "sort -k2 plain"           ALLOW "$(decide "$(j_bash 'sort -k2 f')")"
assert "sort -- -o file ALLOW"    ALLOW "$(decide "$(j_bash 'sort -- -o file')")"
assert "sort -u -- -ofile ALLOW"  ALLOW "$(decide "$(j_bash 'sort -u -- -ofile')")"
assert "sort -o out -- f PASS"    PASS  "$(decide "$(j_bash 'sort -o /tmp/pwned -- f')")"
assert "sort --output= -- PASS"   PASS  "$(decide "$(j_bash 'sort --output=/tmp/pwned -- f')")"
assert "sort -T -- -o PASS"       PASS  "$(decide "$(j_bash 'sort -T -- -o /tmp/pwned f')")"
assert "sort -uT -- -o PASS"      PASS  "$(decide "$(j_bash 'sort -uT -- -o /tmp/pwned f')")"
assert "sort --temporary-directory -- -o PASS" PASS "$(decide "$(j_bash 'sort --temporary-directory -- -o /tmp/pwned f')")"
assert "sort --random-source -- -o PASS" PASS "$(decide "$(j_bash 'sort --random-source -- -o /tmp/pwned f')")"
assert "sort -S -- -o PASS"       PASS  "$(decide "$(j_bash 'sort -S -- -o /tmp/pwned f')")"
assert "sort -T -- --compress-program PASS" PASS "$(decide "$(j_bash 'sort -T -- --compress-program=sh f')")"
assert "sort -k 1 -- -o f ALLOW"  ALLOW "$(decide "$(j_bash 'sort -k 1 -- -o f')")"
assert "sort -T d -- -o f ALLOW"  ALLOW "$(decide "$(j_bash 'sort -T d -- -o f')")"
assert "sort --sort -- -o PASS"   PASS  "$(decide "$(j_bash 'sort --sort -- -o /tmp/pwned f')")"
assert "sort -t -- -o PASS"       PASS  "$(decide "$(j_bash 'sort -t -- -o /tmp/pwned f')")"
assert "sort -k -- -o PASS"       PASS  "$(decide "$(j_bash 'sort -k -- -o /tmp/pwned f')")"
assert "sort -y -- -o PASS"       PASS  "$(decide "$(j_bash 'sort -y -- -o /tmp/pwned f')")"
assert "sort <<< -- -o PASS"      PASS  "$(decide "$(j_bash 'sort <<< -- -o /tmp/pwned f')")"
assert "sort < -- -o PASS"        PASS  "$(decide "$(j_bash 'sort < -- -o /tmp/pwned f')")"
assert "<<< -- sort -o PASS"      PASS  "$(decide "$(j_bash '<<< -- sort -o /tmp/pwned f')")"
assert "sort <<< -- --compress PASS" PASS "$(decide "$(j_bash 'sort <<< -- --compress-program=sh f')")"
assert "sort -T <in -- -o PASS"   PASS  "$(decide "$(j_bash 'sort -T <in -- -o /tmp/pwned f')")"
assert "sort < in -- -o f ALLOW"  ALLOW "$(decide "$(j_bash 'sort < in -- -o f')")"
assert "sort -T</dev/null -- -o PASS"  PASS "$(decide "$(j_bash 'sort -T</dev/null -- -o /tmp/pwned f')")"
assert "sort --temporary-directory</dev/null PASS" PASS "$(decide "$(j_bash 'sort --temporary-directory</dev/null -- -o /tmp/pwned f')")"
assert "sort -S<x -- -o PASS"     PASS  "$(decide "$(j_bash 'sort -S<x -- -o /tmp/pwned f')")"
assert "sort -k<x -- -o PASS"     PASS  "$(decide "$(j_bash 'sort -k<x -- -o /tmp/pwned f')")"
assert "sort -T<<<x compress PASS" PASS "$(decide "$(j_bash 'sort -T<<<x -- --compress-program=sh f')")"
assert "sort <<- -- -o PASS"      PASS  "$(decide "$(j_bash 'sort <<- -- -o /tmp/pwned f')")"
assert "sort << -- -o PASS"       PASS  "$(decide "$(j_bash 'sort << -- -o /tmp/pwned f')")"
assert "sort {fd}<<< -- -o PASS"  PASS  "$(decide "$(j_bash 'sort {fd}<<< -- -o /tmp/pwned f')")"
assert "sort 3<in -- -o f ALLOW"  ALLOW "$(decide "$(j_bash 'sort 3<in -- -o f')")"
assert "sort -T>x -- -o PASS"     PASS  "$(decide "$(j_bash 'sort -T>x -- -o /tmp/pwned f')")"
assert "sort -T''</dev/null PASS" PASS  "$(decide "$(j_bash "sort -T''</dev/null -- -o /tmp/pwned f")")"
assert "rg --pre</dev/null PASS"  PASS  "$(decide "$(j_bash 'rg --pre</dev/null sh pat f')")"
assert "rg --search-zip>x PASS"   PASS  "$(decide "$(j_bash 'rg --search-zip>x pat f')")"
assert "rg pat 2>/dev/null ALLOW" ALLOW "$(decide "$(j_bash 'rg pat f 2>/dev/null')")"
assert "sort -Tdirk -- -o f ALLOW" ALLOW "$(decide "$(j_bash 'sort -Tdirk -- -o f')")"
assert "sort -Tk -- -o f ALLOW"   ALLOW "$(decide "$(j_bash 'sort -Tk -- -o f')")"
assert "sort -uTdirk -- -o f ALLOW" ALLOW "$(decide "$(j_bash 'sort -uTdirk -- -o f')")"

assert "xxd file + redirect"      ALLOW "$(decide "$(j_bash 'xxd file 2>/dev/null')")"
assert "git --git-dir= equals"    ALLOW "$(decide "$(j_bash 'git --git-dir=/repo log --oneline')")"
assert "LC_ALL locale prefix"     ALLOW "$(decide "$(j_bash 'LC_ALL=C sort f')")"
assert "TZ prefix"                ALLOW "$(decide "$(j_bash 'TZ=UTC date')")"
assert "git -C dir still ok"      ALLOW "$(decide "$(j_bash 'git -C /repo log --oneline')")"

assert "cd && jira transition"    ALLOW "$(decide "$(j_bash 'cd /c/repo && node scripts/jira/dist/index.js transition PROJ-65 Done')")"
assert "cd && jira (piped, 2 ops)" ALLOW "$(decide "$(j_bash 'cd /c/repo && node scripts/jira/dist/index.js transition PROJ-65 Done 2>&1 | tail -3 && node scripts/jira/dist/index.js transition PROJ-66 Done 2>&1 | tail -3')")"
assert "cd && cat"                ALLOW "$(decide "$(j_bash 'cd src && cat README.md')")"
assert "cd alone"                 ALLOW "$(decide "$(j_bash 'cd /some/dir')")"
assert "pushd && grep -r"         PASS  "$(decide "$(j_bash 'pushd src && grep -rn TODO .')")"
assert "pushd && grep (no walk)"  ALLOW "$(decide "$(j_bash 'pushd src && grep -n TODO README.md')")"
assert "popd alone"              ALLOW "$(decide "$(j_bash 'popd')")"
assert "cd && rm still PASS"       PASS  "$(decide "$(j_bash 'cd /tmp && rm -rf foo')")"
assert "cd \$(…) substitution"     PASS  "$(decide "$(j_bash 'cd $(cat target) && ls')")"

nl=$'\n'
assert "comment newline body"      ALLOW "$(decide "$(j_bash "node scripts/jira/dist/index.js comment PROJ-26 'first${nl}second'")")"
assert "comment semicolon body"    ALLOW "$(decide "$(j_bash "node scripts/jira/dist/index.js comment PROJ-26 'do x; then y'")")"
assert "comment pipe body"         ALLOW "$(decide "$(j_bash "node scripts/jira/dist/index.js comment PROJ-26 'a | b'")")"
assert "comment gt body"           ALLOW "$(decide "$(j_bash "node scripts/jira/dist/index.js comment PROJ-26 'fewer > more'")")"
assert "comment dq separators"     ALLOW "$(decide "$(j_bash 'node scripts/jira/dist/index.js comment PROJ-26 "a; b | c > d"')")"
assert "jira then rm still PASS"   PASS  "$(decide "$(j_bash "node scripts/jira/dist/index.js get PROJ-1; rm -rf x")")"
assert "real redirect still PASS"  PASS  "$(decide "$(j_bash 'cat foo > realfile.txt')")"
assert "unbalanced quote fails"    PASS  "$(decide "$(j_bash "node scripts/jira/dist/index.js comment PROJ-26 'oops")")"

decide_in() {
    local dir="$1" out
    out=$(cd "$dir" && printf '%s' "$2" | bash "$HOOK" 2>/dev/null)
    if grepq "$out" '"permissionDecision":"allow"'; then echo "ALLOW"; else echo "PASS"; fi
}

FWL_ROOT=$(mktemp -d); if command -v cygpath >/dev/null 2>&1; then FWL_ROOT=$(cygpath -m "$FWL_ROOT"); fi
# shellcheck disable=SC2329,SC2317
fwl_cleanup() {
    if [ -n "${FWL_ROOT:-}" ] && [ -d "$FWL_ROOT" ]; then
        rm -rf "$FWL_ROOT" 2>/dev/null || true
    fi
    if [ -n "${WIN_JQ_SHIM_DIR:-}" ] && [ -d "$WIN_JQ_SHIM_DIR" ]; then
        rm -rf "$WIN_JQ_SHIM_DIR" 2>/dev/null || true
    fi
}
trap fwl_cleanup EXIT
FWL_REPO="$FWL_ROOT/repo"
git init -q --initial-branch=main "$FWL_REPO" 2>/dev/null || { git init -q "$FWL_REPO"; git -C "$FWL_REPO" symbolic-ref HEAD refs/heads/main; }
git -C "$FWL_REPO" -c user.email=t@test.com -c user.name=test commit -q --allow-empty -m c1
git -C "$FWL_REPO" checkout -q -b feat/x

assert "fwl bare on feat"          ALLOW "$(decide_in "$FWL_REPO" "$(j_bash 'git push --force-with-lease')")"
assert "fwl =val on feat"          ALLOW "$(decide_in "$FWL_REPO" "$(j_bash 'git push --force-with-lease=origin/feat origin feat/x')")"
assert "fwl with -C on feat"       ALLOW "$(decide_in "$FWL_REPO" "$(j_bash 'git -C . push --force-with-lease origin feat/x')")"
assert "bare --force on feat"      PASS  "$(decide_in "$FWL_REPO" "$(j_bash 'git push --force origin feat/x')")"
assert "bare -f on feat"           PASS  "$(decide_in "$FWL_REPO" "$(j_bash 'git push -f origin feat/x')")"
assert "lease+bare force on feat"  PASS  "$(decide_in "$FWL_REPO" "$(j_bash 'git push --force-with-lease --force origin feat/x')")"
assert "fwl targets main ref"      PASS  "$(decide_in "$FWL_REPO" "$(j_bash 'git push --force-with-lease origin main')")"
assert "fwl targets origin/main"   PASS  "$(decide_in "$FWL_REPO" "$(j_bash 'git push --force-with-lease origin HEAD:main')")"
assert "fwl +main force refspec"   PASS  "$(decide_in "$FWL_REPO" "$(j_bash 'git push --force-with-lease origin +main')")"
assert "fwl targets master ref"    PASS  "$(decide_in "$FWL_REPO" "$(j_bash 'git push --force-with-lease origin master')")"
assert "fwl targets HEAD:master"   PASS  "$(decide_in "$FWL_REPO" "$(j_bash 'git push --force-with-lease origin HEAD:master')")"
assert "fwl +master force refspec" PASS  "$(decide_in "$FWL_REPO" "$(j_bash 'git push --force-with-lease origin +master')")"
assert "fwl targets origin/master" PASS  "$(decide_in "$FWL_REPO" "$(j_bash 'git push --force-with-lease origin/master')")"
assert "fwl master:* refspec"      PASS  "$(decide_in "$FWL_REPO" "$(j_bash 'git push --force-with-lease origin master:feat/x')")"
assert "fwl with -c pager sink"    PASS  "$(decide_in "$FWL_REPO" "$(j_bash 'git -c core.pager=sh push --force-with-lease')")"
assert "plain push still PASS"     PASS  "$(decide_in "$FWL_REPO" "$(j_bash 'git push origin feat/x')")"

git -C "$FWL_REPO" checkout -q main
assert "fwl on main branch"        PASS  "$(decide_in "$FWL_REPO" "$(j_bash 'git push --force-with-lease')")"
git -C "$FWL_REPO" checkout -q -b master
assert "fwl on master branch"      PASS  "$(decide_in "$FWL_REPO" "$(j_bash 'git push --force-with-lease')")"
git -C "$FWL_REPO" checkout -q --detach
assert "fwl detached HEAD"         PASS  "$(decide_in "$FWL_REPO" "$(j_bash 'git push --force-with-lease')")"

assert "find / no maxdepth"        DENY  "$(decide "$(j_bash 'find / -iname harvest-clips -not -path /node_modules/')")"
assert "find windows drive root"   DENY  "$(decide "$(j_bash 'find C:\ -name x')")"
assert "find \$HOME root"          DENY  "$(decide "$(j_bash 'find $HOME -name x')")"
assert "find ~ root"               DENY  "$(decide "$(j_bash 'find ~ -name x')")"
assert "find /c msys drive root"   DENY  "$(decide "$(j_bash 'find /c -iname y')")"
REFUSAL_TEXT="$(printf '%s' "$(j_bash 'find / -iname x')" | bash "$HOOK" 2>/dev/null)"
assert "rootwalk refusal names git ls-files and -maxdepth" PASS "$(if grepq "$REFUSAL_TEXT" -F 'git ls-files' && grepq "$REFUSAL_TEXT" -F -- '-maxdepth'; then echo PASS; else echo FAIL; fi)"
assert "rootwalk refusal does not name the Glob tool" PASS "$(if grepq "$REFUSAL_TEXT" -i 'Glob tool'; then echo FAIL; else echo PASS; fi)"
assert "find . still ALLOW"        ALLOW "$(decide "$(j_bash "find . -name '*.md'")")"
assert "find scripts still ALLOW"  ALLOW "$(decide "$(j_bash 'find scripts -type f')")"
assert "find /c/subpath ALLOW"     ALLOW "$(decide "$(j_bash 'find /c/Users/x/repo -iname y')")"
assert "find / with maxdepth"      ALLOW "$(decide "$(j_bash 'find / -maxdepth 2 -name x')")"
assert "find / bypass env"         ALLOW "$(FIND_ROOTWALK_OK=1 decide "$(j_bash 'find / -iname x')")"
assert "find . -delete still PASS" PASS  "$(decide "$(j_bash 'find . -delete')")"

assert "find . -name tilde-expr"   ALLOW "$(decide "$(j_bash 'find . -name "~"')")"
assert "find . -path HOME-expr"    ALLOW "$(decide "$(j_bash 'find . -path "$HOME"')")"
assert "find scripts -newer tilde" ALLOW "$(decide "$(j_bash 'find scripts -newer ~')")"
assert "find . -iname slash-expr"  ALLOW "$(decide "$(j_bash 'find . -iname "/"')")"
assert "find no path operand"      ALLOW "$(decide "$(j_bash 'find -iname x')")"
assert "find HOME/ trailing slash" DENY  "$(decide "$(j_bash 'find $HOME/ -iname x')")"

assert "find -L / leading option"  DENY  "$(decide "$(j_bash 'find -L / -name x')")"
assert "find -name -maxdepth val"  DENY  "$(decide "$(j_bash 'find / -name -maxdepth')")"
assert "find w/ substitution DENY" DENY  "$(decide "$(j_bash 'find / -iname $(hostname)')")"
assert "find quoted -maxdepth"     ALLOW "$(decide "$(j_bash 'find / "-maxdepth" 2 -name x')")"
assert "bypass=0 still DENIES"     DENY  "$(FIND_ROOTWALK_OK=0 decide "$(j_bash 'find / -iname x')")"
assert "bypass=1 still ALLOWS"     ALLOW "$(FIND_ROOTWALK_OK=1 decide "$(j_bash 'find / -iname x')")"

assert "maxdepth inside -exec DENY" DENY  "$(decide "$(j_bash 'find / -exec echo -maxdepth 2 ;')")"
assert "real -maxdepth still ALLOW" ALLOW "$(decide "$(j_bash 'find / -maxdepth 2 -name x')")"
assert "find . -delete still PASS2" PASS  "$(decide "$(j_bash 'find . -delete')")"

NOLIB_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/aasb-nolib.XXXXXX")" || { echo "FAIL mktemp for the no-lib fixture"; exit 1; }
mkdir -p "$NOLIB_ROOT/scripts/hooks"
cp "$HOOK" "$NOLIB_ROOT/scripts/hooks/auto-approve-safe-bash.sh"
decide_nolib() {
    local out
    out=$(printf '%s' "$1" | bash "$NOLIB_ROOT/scripts/hooks/auto-approve-safe-bash.sh" 2>/dev/null)
    if grepq "$out" '"permissionDecision":"deny"'; then
        echo "DENY"
    elif grepq "$out" '"permissionDecision":"allow"'; then
        echo "ALLOW"
    else
        echo "PASS"
    fi
}
assert "find / no maxdepth, NO lib.sh present" DENY "$(decide_nolib "$(j_bash 'find / -iname harvest-clips -not -path /node_modules/')")"
rm -rf "$NOLIB_ROOT"

assert "find /// canonicalizes"    DENY  "$(decide "$(j_bash 'find /// -name x')")"
assert "find /. canonicalizes"     DENY  "$(decide "$(j_bash 'find /. -name x')")"
assert "find /./ canonicalizes"    DENY  "$(decide "$(j_bash 'find /./ -name x')")"
assert "find -- / honors terminator" DENY "$(decide "$(j_bash 'find -- / -name x')")"
assert "bounded -exec + -maxdepth" PASS  "$(decide "$(j_bash 'find / -exec echo {} \; -maxdepth 2')")"
assert "find / -delete DENY"       DENY  "$(decide "$(j_bash 'find / -delete')")"
assert "find / -delete -maxdepth"  PASS  "$(decide "$(j_bash 'find / -delete -maxdepth 2')")"

assert "find C:\\\\ double backslash" DENY "$(decide "$(j_bash 'find C:\\ -name x')")"
assert "find \$USERPROFILE"        DENY  "$(decide "$(j_bash 'find $USERPROFILE -name x')")"
assert "find \${USERPROFILE}/"     DENY  "$(decide "$(j_bash 'find ${USERPROFILE}/ -name x')")"
assert "find /c/Users/x/repo ALLOW2" ALLOW "$(decide "$(j_bash 'find /c/Users/x/repo -iname y')")"

assert "find single-quoted HOME literal" ALLOW "$(decide "$(j_bash "find '\$HOME' -name x")")"
assert "find single-quoted USERPROFILE literal" ALLOW "$(decide "$(j_bash "find '\${USERPROFILE}' -name x")")"
assert "find slash + empty quotes" DENY "$(decide "$(j_bash "find /'' -name x")")"
assert "find empty quotes + slash" DENY "$(decide "$(j_bash "find ''/ -name x")")"
assert "find ANSI-C quoted slash"   PASS "$(decide "$(j_bash "find \$'/' -name x")")"
assert "find ANSI-C hex slash"      PASS "$(decide "$(j_bash "find \$'\x2f' -name x")")"
assert "find ANSI-C octal slash"    PASS "$(decide "$(j_bash "find \$'\57' -name x")")"
assert "find locale-quoted slash"   PASS "$(decide "$(j_bash 'find $"/" -name x')")"
assert "locale-quoted binary"       PASS "$(decide "$(j_bash '$"cat" README.md')")"
assert "find continued root"         DENY  "$(decide "$(j_bash "find /\\${nl} -name x")")"
assert "find continued non-root"     ALLOW "$(decide "$(j_bash "find /\\${nl}-name x")")"
assert "escaped-space binary stays PASS" PASS "$(decide "$(j_bash 'git\ status')")"
assert "find /tmp/.. canonicalizes" DENY  "$(decide "$(j_bash 'find /tmp/.. -name x')")"
assert "find nested /.. to root"    DENY  "$(decide "$(j_bash 'find /tmp/foo/../.. -name x')")"
assert "find /tmp/.. with maxdepth" PASS  "$(decide "$(j_bash 'find /tmp/.. -maxdepth 1 -name x')")"
assert "find /tmp/../var scoped"    PASS  "$(decide "$(j_bash 'find /tmp/../var -name x')")"
assert "find /tmp/..hidden scoped"  ALLOW "$(decide "$(j_bash 'find /tmp/..hidden -name x')")"
assert "find /.. expression arg"    ALLOW "$(decide "$(j_bash 'find . -path /tmp/..')")"
assert "find single-quoted tilde literal" ALLOW "$(decide "$(j_bash "find '~' -name x")")"
assert "find double-quoted tilde literal" ALLOW "$(decide "$(j_bash 'find "~" -name x')")"
assert "find escaped tilde literal"       ALLOW "$(decide "$(j_bash 'find \~ -name x')")"

QL_R=/home/u/luna/handovers
QL_DOC="$QL_R/yotamleo/himmel/ACME-1-legN1-2026-09-18.md"
QL_TOK='cachyos-x8664-pid3377422'
QL_HERE="$(cd "$(dirname "$HOOK")/../.." && pwd -P)"
QL_PRIMARY="$(git -C "$QL_HERE" worktree list --porcelain | sed -n '1s/^worktree //p')"
QL_FAKE="$(mktemp -d "${TMPDIR:-/tmp}/ql-fake.XXXXXX")"; mkdir -p "$QL_FAKE/scripts/handover" "$QL_FAKE/.git"; : > "$QL_FAKE/scripts/handover/queue-lock.sh"
assert "precondition: primary checkout resolved"  ALLOW "$([ -f "$QL_PRIMARY/scripts/handover/queue-lock.sh" ] && echo ALLOW || echo "PASS:$QL_PRIMARY")"
assert "queue-lock release (abs, own checkout)" ALLOW "$(decide "$(j_bash "HANDOVER_DIR=$QL_R bash $QL_HERE/scripts/handover/queue-lock.sh release $QL_DOC $QL_TOK")")"
assert "queue-lock release (abs, primary)"      ALLOW "$(decide "$(j_bash "HANDOVER_DIR=$QL_R bash $QL_PRIMARY/scripts/handover/queue-lock.sh release $QL_DOC $QL_TOK")")"
assert "ctl: lookalike abs path (absent)"       PASS  "$(decide "$(j_bash "HANDOVER_DIR=$QL_R bash /tmp/x-acme-3131-absent/scripts/handover/queue-lock.sh release $QL_DOC $QL_TOK")")"
assert "ctl: lookalike abs path (exists + .git)" PASS "$(decide "$(j_bash "HANDOVER_DIR=$QL_R bash $QL_FAKE/scripts/handover/queue-lock.sh release $QL_DOC $QL_TOK")")"
QL_REL="HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh release $QL_DOC $QL_TOK"
assert "ctl: rel script, payload cwd = lookalike dir"  PASS  "$(decide "$(j_bash_cwd "$QL_FAKE" "$QL_REL")")"
assert "ctl: rel script, payload cwd = absent dir"     PASS  "$(decide "$(j_bash_cwd /tmp/x-acme-3131-absent "$QL_REL")")"
assert "ctl: rel script, payload cwd = sub-dir"        PASS  "$(decide "$(j_bash_cwd "$QL_HERE/scripts" "$QL_REL")")"
assert "rel script, payload cwd = own checkout"        ALLOW "$(decide "$(j_bash_cwd "$QL_HERE" "$QL_REL")")"
assert "rel script, payload cwd = primary checkout"    ALLOW "$(decide "$(j_bash_cwd "$QL_PRIMARY" "$QL_REL")")"
assert "ctl: rel script, no payload cwd, PWD = lookalike"  PASS  "$(decide_in "$QL_FAKE" "$(j_bash "$QL_REL")")"
assert "ctl: rel script, no payload cwd, PWD = own checkout" PASS "$(decide_in "$QL_HERE" "$(j_bash "$QL_REL")")"
assert "ctl: rel script, no payload cwd, PWD = primary"      PASS "$(decide_in "$QL_PRIMARY" "$(j_bash "$QL_REL")")"
assert "ctl: rel script, relative payload cwd (.)"           PASS "$(decide_in "$QL_HERE" "$(j_bash_cwd . "$QL_REL")")"
assert "ctl: rel script, relative payload cwd (name)"        PASS "$(decide_in "$(dirname "$QL_HERE")" "$(j_bash_cwd "$(basename "$QL_HERE")" "$QL_REL")")"
assert "ctl: payload cwd (lookalike) beats PWD (real)" PASS  "$(decide_in "$QL_HERE" "$(j_bash_cwd "$QL_FAKE" "$QL_REL")")"
assert "payload cwd (real) beats PWD (lookalike)"      ALLOW "$(decide_in "$QL_FAKE" "$(j_bash_cwd "$QL_HERE" "$QL_REL")")"
rm -rf "$QL_FAKE"
assert "queue-lock release (HANDOVER_DIR, rel script)" ALLOW "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh release $QL_DOC $QL_TOK")")"
assert "queue-lock release (no HANDOVER_DIR)"   ALLOW "$(decide "$(j_bash_cwd "$QL_HERE" "bash scripts/handover/queue-lock.sh release $QL_DOC $QL_TOK")")"
assert "queue-lock acquire"                     ALLOW "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh acquire $QL_DOC")")"
assert "queue-lock heartbeat"                   ALLOW "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh heartbeat $QL_DOC $QL_TOK")")"
assert "queue-lock status"                      ALLOW "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh status $QL_DOC")")"
assert "queue-lock status --sweep"              ALLOW "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh status --sweep $QL_R")")"
assert "ctl: git log && queue-lock release"     PASS "$(decide "$(j_bash_cwd "$QL_HERE" "git log --oneline -1 && HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh release $QL_DOC $QL_TOK")")"
assert "ctl: queue-lock release && git log"     PASS "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh release $QL_DOC $QL_TOK && git log")")"
assert "ctl: echo ; queue-lock release"         PASS "$(decide "$(j_bash_cwd "$QL_HERE" "echo x; HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh release $QL_DOC $QL_TOK")")"
assert "ctl: pipe INTO queue-lock"              PASS "$(decide "$(j_bash_cwd "$QL_HERE" "cat $QL_DOC | HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh release $QL_DOC $QL_TOK")")"
assert "ctl: queue-lock | tail"                 PASS "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh status $QL_DOC | tail -1")")"
assert "ctl: queue-lock > file"                 PASS "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh status $QL_DOC > /tmp/out")")"
assert "ctl: force-release env prefix"          PASS "$(decide "$(j_bash_cwd "$QL_HERE" "QUEUE_LOCK_FORCE_RELEASE=1 bash scripts/handover/queue-lock.sh release $QL_DOC")")"
assert "ctl: second assignment"                 PASS "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=$QL_R QUEUE_LOCK_FORCE_RELEASE=1 bash scripts/handover/queue-lock.sh release $QL_DOC")")"
assert "ctl: other script name"                 PASS "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=$QL_R bash scripts/handover/other.sh release $QL_DOC $QL_TOK")")"
assert "ctl: bash flag before script"           PASS "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=$QL_R bash -x scripts/handover/queue-lock.sh release $QL_DOC $QL_TOK")")"
assert "ctl: unknown verb"                      PASS "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh force-release $QL_DOC")")"
assert "ctl: doc outside HANDOVER_DIR"          PASS "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh release /etc/passwd.md $QL_TOK")")"
assert "ctl: dot-dot doc"                       PASS "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh release $QL_R/../x.md $QL_TOK")")"
assert "ctl: variable doc"                      PASS "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh release \$DOC $QL_TOK")")"
assert "ctl: variable HANDOVER_DIR"             PASS "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=\$X bash scripts/handover/queue-lock.sh release $QL_DOC $QL_TOK")")"
assert "ctl: extra trailing arg"                PASS "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh release $QL_DOC $QL_TOK extra")")"
assert "ctl: relative doc"                      PASS "$(decide "$(j_bash_cwd "$QL_HERE" "bash scripts/handover/queue-lock.sh release yotamleo/x.md $QL_TOK")")"
assert "ctl: non-.md doc"                       PASS "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh release $QL_R/x.txt $QL_TOK")")"
assert "ctl: other bash script"                 PASS "$(decide "$(j_bash "bash scripts/handover/merge-on-green.sh 1 --jira-transition")")"
QL_LONE="HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh status $QL_DOC"
assert "ctl: trailing &"                        PASS "$(decide "$(j_bash_cwd "$QL_HERE" "$QL_LONE &")")"
assert "ctl: trailing ;"                        PASS "$(decide "$(j_bash_cwd "$QL_HERE" "$QL_LONE;")")"
assert "ctl: trailing && (empty tail)"          PASS "$(decide "$(j_bash_cwd "$QL_HERE" "$QL_LONE &&")")"
assert "ctl: trailing || (empty tail)"          PASS "$(decide "$(j_bash_cwd "$QL_HERE" "$QL_LONE ||")")"
assert "ctl: trailing |  (empty tail)"          PASS "$(decide "$(j_bash_cwd "$QL_HERE" "$QL_LONE |")")"
assert "lone command + bare trailing newline"   ALLOW "$(decide "$(j_bash_cwd "$QL_HERE" "$QL_LONE"$'\n')")"
assert "ctl: newline + whitespace tail"         PASS "$(decide "$(j_bash_cwd "$QL_HERE" "$QL_LONE"$'\n  ')")"
assert "ctl: newline + second command"          PASS "$(decide "$(j_bash_cwd "$QL_HERE" "$QL_LONE"$'\necho x')")"
assert "ctl: leading newline + command"         PASS "$(decide "$(j_bash_cwd "$QL_HERE" $'\n'"$QL_LONE")")"
assert "ctl: trailing ;;"                       PASS "$(decide "$(j_bash_cwd "$QL_HERE" "$QL_LONE ;;")")"
assert "ctl: leading ;"                         PASS "$(decide "$(j_bash_cwd "$QL_HERE" "; $QL_LONE")")"
assert "ctl: leading &&"                        PASS "$(decide "$(j_bash_cwd "$QL_HERE" "&& $QL_LONE")")"
assert "ctl: release trailing &"                PASS "$(decide "$(j_bash_cwd "$QL_HERE" "HANDOVER_DIR=$QL_R bash scripts/handover/queue-lock.sh release $QL_DOC $QL_TOK &")")"
assert "the lone command still approves"        ALLOW "$(decide "$(j_bash_cwd "$QL_HERE" "$QL_LONE")")"

QD_R='C:/luna/handovers'
QD_DOC="$QD_R/yotamleo/himmel/ACME-1-legN1-2026-09-18.md"
qd() { decide "$(j_bash_cwd "$QL_HERE" "$1")"; }
QD_S="bash scripts/handover/queue-lock.sh"
assert "drive: HANDOVER_DIR + doc, release"         ALLOW "$(qd "HANDOVER_DIR=$QD_R $QD_S release $QD_DOC $QL_TOK")"
assert "drive: HANDOVER_DIR C:/ + doc /c/"          ALLOW "$(qd "HANDOVER_DIR=$QD_R $QD_S release /c/luna/handovers/y/x.md $QL_TOK")"
assert "drive: HANDOVER_DIR /c/ + doc C:/"          ALLOW "$(qd "HANDOVER_DIR=/c/luna/handovers $QD_S release $QD_DOC $QL_TOK")"
assert "drive: lower-case drive vs upper-case doc"  ALLOW "$(qd "HANDOVER_DIR=c:/luna/handovers $QD_S release $QD_DOC $QL_TOK")"
assert "drive: upper-case HANDOVER_DIR, lower doc"  ALLOW "$(qd "HANDOVER_DIR=C:/luna/handovers $QD_S acquire c:/luna/handovers/y/x.md")"
assert "drive: HANDOVER_DIR with a trailing slash"  ALLOW "$(qd "HANDOVER_DIR=$QD_R/ $QD_S status $QD_DOC")"
assert "drive: single-quoted backslash spelling"    ALLOW "$(qd "HANDOVER_DIR='C:\\luna\\handovers' $QD_S heartbeat 'C:\\luna\\handovers\\y\\x.md' $QL_TOK")"
assert "drive: doc alone, acquire"                  ALLOW "$(qd "$QD_S acquire C:/luna/handovers/y/x.md")"
assert "drive: sweep dir"                           ALLOW "$(qd "$QD_S status --sweep $QD_R")"
assert "drive: sweep dir, HANDOVER_DIR"             ALLOW "$(qd "HANDOVER_DIR=$QD_R $QD_S status --sweep $QD_R")"
assert "drive: sweep dir, backslash"                ALLOW "$(qd "$QD_S status --sweep 'C:\\luna\\handovers'")"
QD_DRV="$(mktemp -d "${TMPDIR:-/tmp}/qd-drv.XXXXXX")"
QD_FAKE="$(mktemp -d "${TMPDIR:-/tmp}/qd-fake.XXXXXX")"; mkdir -p "$QD_FAKE/scripts/handover" "$QD_FAKE/.git"; : > "$QD_FAKE/scripts/handover/queue-lock.sh"
ln -s "$QL_HERE" "$QD_DRV/C:" 2>/dev/null; ln -s "$QL_HERE" "$QD_DRV/c:" 2>/dev/null; ln -s "$QD_FAKE" "$QD_DRV/D:" 2>/dev/null; ln -s "$QL_HERE" "$QD_DRV/C:\\" 2>/dev/null
if [ -f "$QD_DRV/C:/scripts/handover/queue-lock.sh" ] && [ -f "$QD_DRV/c:/scripts/handover/queue-lock.sh" ] && [ -f "$QD_DRV/D:/scripts/handover/queue-lock.sh" ]; then
    qdd() { decide_in "$QD_DRV" "$(j_bash "$1")"; }
    assert "ctl: drive abs script C:/, own checkout"    PASS "$(qdd "HANDOVER_DIR=$QD_R bash C:/scripts/handover/queue-lock.sh release $QD_DOC $QL_TOK")"
    assert "ctl: drive abs script c:/ (lower-case)"     PASS "$(qdd "HANDOVER_DIR=$QD_R bash c:/scripts/handover/queue-lock.sh release $QD_DOC $QL_TOK")"
    assert "ctl: drive abs script, single-quoted \\"     PASS "$(qdd "HANDOVER_DIR=$QD_R bash 'C:\\scripts\\handover\\queue-lock.sh' release $QD_DOC $QL_TOK")"
    assert "ctl: drive abs script, double-quoted \\"     PASS "$(qdd "HANDOVER_DIR=$QD_R bash \"C:\\scripts\\handover\\queue-lock.sh\" release $QD_DOC $QL_TOK")"
    assert "ctl: drive abs script, unquoted \\\\"        PASS "$(qdd "HANDOVER_DIR=$QD_R bash C:\\\\scripts\\\\handover\\\\queue-lock.sh release $QD_DOC $QL_TOK")"
    assert "ctl: drive abs script + sweep"              PASS "$(qdd "bash C:/scripts/handover/queue-lock.sh status --sweep $QD_R")"
    assert "ctl: rel script, drive payload cwd on POSIX" PASS "$(decide_in "$QD_DRV" "$(j_bash_cwd C:/ "$QD_S status $QL_DOC")")"
    assert "ctl: rel script, backslash payload cwd"     PASS "$(decide_in "$QD_DRV" "$(j_bash_cwd "C:\\" "$QD_S status $QL_DOC")")"
    assert "ctl: drive abs script, lookalike checkout (exists + .git)" PASS "$(qdd "HANDOVER_DIR=$QD_R bash D:/scripts/handover/queue-lock.sh release $QD_DOC $QL_TOK")"
    assert "ctl: drive abs script, drive not present"   PASS "$(qdd "HANDOVER_DIR=$QD_R bash E:/scripts/handover/queue-lock.sh release $QD_DOC $QL_TOK")"
else
    echo "SKIP drive: abs script rows (cannot create C:/c:/D: symlinks here)"
fi
rm -rf "$QD_DRV" "$QD_FAKE"
assert "ctl: drive abs script, lookalike (absent)"  PASS "$(qd "HANDOVER_DIR=$QD_R bash C:/tmp/x-acme-3192-absent/scripts/handover/queue-lock.sh release $QD_DOC $QL_TOK")"
assert "ctl: drive abs script, dot-dot root"        PASS "$(qd "HANDOVER_DIR=$QD_R bash C:/x/../scripts/handover/queue-lock.sh release $QD_DOC $QL_TOK")"
assert "ctl: drive doc, other drive"                PASS "$(qd "HANDOVER_DIR=$QD_R $QD_S release D:/luna/handovers/y/x.md $QL_TOK")"
assert "ctl: drive doc outside HANDOVER_DIR"        PASS "$(qd "HANDOVER_DIR=$QD_R $QD_S release C:/other/x.md $QL_TOK")"
assert "ctl: mixed spelling escape (C:/a vs /c/b)"  PASS "$(qd "HANDOVER_DIR=C:/a $QD_S release /c/b/x.md $QL_TOK")"
assert "ctl: mixed spelling escape (/c/a vs C:/b)"  PASS "$(qd "HANDOVER_DIR=/c/a $QD_S release C:/b/x.md $QL_TOK")"
assert "ctl: sibling with the root as a name prefix" PASS "$(qd "HANDOVER_DIR=$QD_R $QD_S release C:/luna/handovers-evil/x.md $QL_TOK")"
assert "ctl: drive doc, dot-dot"                    PASS "$(qd "HANDOVER_DIR=$QD_R $QD_S release C:/luna/handovers/../x.md $QL_TOK")"
assert "ctl: drive doc, dot-dot backslash"          PASS "$(qd "HANDOVER_DIR=$QD_R $QD_S release 'C:\\luna\\handovers\\..\\x.md' $QL_TOK")"
assert "ctl: drive HANDOVER_DIR, dot-dot"           PASS "$(qd "HANDOVER_DIR=C:/luna/../x $QD_S release C:/luna/../x/y.md $QL_TOK")"
assert "ctl: drive sweep dir, dot-dot"              PASS "$(qd "$QD_S status --sweep C:/luna/..")"
assert "ctl: drive doc, not .md"                    PASS "$(qd "HANDOVER_DIR=$QD_R $QD_S release C:/luna/handovers/x.txt $QL_TOK")"
assert "ctl: drive-relative doc (C:x)"              PASS "$(qd "$QD_S acquire C:luna/x.md")"
assert "ctl: unquoted backslash doc (bash eats \\)" PASS "$(qd "$QD_S acquire C:\\luna\\x.md")"
assert "ctl: variable in a drive path"              PASS "$(qd "$QD_S acquire C:/\$X/x.md")"
assert "ctl: drive doc, unknown verb"               PASS "$(qd "HANDOVER_DIR=$QD_R $QD_S force-release $QD_DOC")"
assert "ctl: drive doc, extra arg"                  PASS "$(qd "HANDOVER_DIR=$QD_R $QD_S release $QD_DOC $QL_TOK extra")"
assert "ctl: drive trailing &"                      PASS "$(qd "HANDOVER_DIR=$QD_R $QD_S status $QD_DOC &")"
assert "ctl: drive trailing ;"                      PASS "$(qd "HANDOVER_DIR=$QD_R $QD_S status $QD_DOC;")"
assert "ctl: drive doc, compound"                   PASS "$(qd "git log -1 && HANDOVER_DIR=$QD_R $QD_S status $QD_DOC")"
assert "ctl: POSIX doc with a backslash"            PASS "$(qd "HANDOVER_DIR=$QL_R $QD_S status '$QL_R/y/a\\..\\b.md'")"
assert "ctl: UNC doc under a UNC HANDOVER_DIR"      PASS "$(qd "HANDOVER_DIR=//host/share/h $QD_S release //host/share/h/x.md $QL_TOK")"
assert "ctl: UNC doc alone"                         PASS "$(qd "$QD_S acquire //host/share/x.md")"
assert "ctl: UNC HANDOVER_DIR, POSIX doc"           PASS "$(qd "HANDOVER_DIR=//host/share $QD_S status /host/share/x.md")"
assert "ctl: UNC sweep dir"                         PASS "$(qd "$QD_S status --sweep //host/share/h")"
assert "ctl: UNC abs script path"                   PASS "$(qd "HANDOVER_DIR=$QL_R bash //host/share/scripts/handover/queue-lock.sh release $QL_DOC $QL_TOK")"
assert "the POSIX lone command still approves"      ALLOW "$(qd "HANDOVER_DIR=$QL_R $QD_S status $QL_DOC")"

assert "ctl: HANDOVER_DIR=/ + any doc"              PASS "$(qd "HANDOVER_DIR=/ $QD_S status /etc/x.md")"
assert "ctl: HANDOVER_DIR=/ + doc, release"         PASS "$(qd "HANDOVER_DIR=/ $QD_S release /etc/x.md $QL_TOK")"
assert "ctl: HANDOVER_DIR=/ + sweep"                PASS "$(qd "HANDOVER_DIR=/ $QD_S status --sweep $QL_R")"
assert "ctl: HANDOVER_DIR=C:/ + drive doc"          PASS "$(qd "HANDOVER_DIR=C:/ $QD_S status C:/x.md")"
assert "ctl: HANDOVER_DIR=C:/ + any drive-C doc"    PASS "$(qd "HANDOVER_DIR=C:/ $QD_S status C:/Windows/x.md")"
assert "ctl: HANDOVER_DIR=/c + doc"                 PASS "$(qd "HANDOVER_DIR=/c $QD_S status /c/x.md")"
assert "ctl: HANDOVER_DIR=/c/ + doc"                PASS "$(qd "HANDOVER_DIR=/c/ $QD_S status /c/x.md")"
assert "ctl: HANDOVER_DIR=c:/ (lower) + doc"        PASS "$(qd "HANDOVER_DIR=c:/ $QD_S status /c/x.md")"
assert "ctl: HANDOVER_DIR='C:\\' (quoted) + doc"     PASS "$(qd "HANDOVER_DIR='C:\\' $QD_S status 'C:\\x.md'")"
assert "ctl: HANDOVER_DIR=/c// (repeated slash)"    PASS "$(qd "HANDOVER_DIR=/c// $QD_S status /c//x.md")"
assert "ctl: HANDOVER_DIR=// (slash-form UNC root)" PASS "$(qd "HANDOVER_DIR=// $QD_S status //x.md")"
assert "ctl: HANDOVER_DIR=// + POSIX doc"           PASS "$(qd "HANDOVER_DIR=// $QD_S status /etc/x.md")"
assert "ctl: HANDOVER_DIR=/// + doc"                PASS "$(qd "HANDOVER_DIR=/// $QD_S status /etc/x.md")"
assert "ctl: HANDOVER_DIR=/. + any doc"             PASS "$(qd "HANDOVER_DIR=/. $QD_S status /etc/x.md")"
assert "ctl: HANDOVER_DIR=/./ + any doc"            PASS "$(qd "HANDOVER_DIR=/./ $QD_S status /./etc/x.md")"
assert "ctl: HANDOVER_DIR=/c/. + drive doc"         PASS "$(qd "HANDOVER_DIR=/c/. $QD_S status /c/./x.md")"
assert "ctl: HANDOVER_DIR=C:/. + drive doc"         PASS "$(qd "HANDOVER_DIR=C:/. $QD_S status C:/./x.md")"
assert "ctl: HANDOVER_DIR=/./c + drive doc"         PASS "$(qd "HANDOVER_DIR=/./c $QD_S status /./c/x.md")"
assert "ctl: HANDOVER_DIR=/tmp/./h + contained doc" PASS "$(qd "HANDOVER_DIR=/tmp/./h $QD_S status /tmp/./h/x.md")"
assert "ctl: HANDOVER_DIR=/a + doc outside it"      PASS  "$(qd "HANDOVER_DIR=/a $QD_S status /tmp/anywhere-else/x.md")"
assert "ctl: HANDOVER_DIR=/a + contained doc"       PASS  "$(qd "HANDOVER_DIR=/a $QD_S status /a/x.md")"
assert "HANDOVER_DIR=/cc + contained doc"           ALLOW "$(qd "HANDOVER_DIR=/cc $QD_S status /cc/x.md")"
assert "HANDOVER_DIR=/a/b + contained doc"          ALLOW "$(qd "HANDOVER_DIR=/a/b $QD_S status /a/b/x.md")"
assert "HANDOVER_DIR=C:/a + contained doc"          ALLOW "$(qd "HANDOVER_DIR=C:/a $QD_S status /c/a/x.md")"
assert "ctl: HANDOVER_DIR=/a/b + doc outside it"    PASS  "$(qd "HANDOVER_DIR=/a/b $QD_S status /a/x.md")"

IS_TMP="$(mktemp -d "${TMPDIR:-/tmp}/is-anchor.XXXXXX")" || { echo "FAIL mktemp for the impacted-suites anchor fixture"; exit 1; }
IS_A="$IS_TMP/anchor"; IS_W="$IS_TMP/wt"
isg() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1; }
mkdir -p "$IS_A/scripts/cr"
printf 'echo impacted\n' > "$IS_A/scripts/cr/impacted-suites.sh"
printf 'echo other\n' > "$IS_A/scripts/cr/other.sh"
isg init -q -b main "$IS_A"; isg -C "$IS_A" add -A; isg -C "$IS_A" commit -qm base
isg -C "$IS_A" worktree add -q -b feat "$IS_W"
mkdir -p "$IS_W/sub"
is_dec() {
    local out
    out=$(j_bash_cwd "$1" "$2" | HIMMEL_REPO="$IS_A" bash "$HOOK" 2>/dev/null)
    if grepq "$out" '"permissionDecision":"allow"'; then echo ALLOW; else echo PASS; fi
}
IS_R="$(printf 'a%.0s' $(seq 40))..$(printf 'b%.0s' $(seq 40))"
IS_REL="bash scripts/cr/impacted-suites.sh"
IS_ABS="bash \"$IS_W/scripts/cr/impacted-suites.sh\""
IS_HD="<<'IMPACTED_EOF'"
IS_BODY=$'SUITE scripts/hooks/test-x.sh = PASS\nSUITE scripts/y.test.mjs = SKIP no node here; won'"'"'t $(run) `this`'
assert "precondition: impacted-suites anchor fixture built" ALLOW "$([ -f "$IS_W/scripts/cr/impacted-suites.sh" ] && echo ALLOW || echo PASS)"
assert "impacted-suites listing (rel, worktree root)"   ALLOW "$(is_dec "$IS_W" "$IS_REL $IS_R")"
assert "impacted-suites listing (rel, anchor root)"     ALLOW "$(is_dec "$IS_A" "$IS_REL $IS_R")"
assert "impacted-suites listing (abs, quoted)"          ALLOW "$(is_dec "$IS_TMP" "$IS_ABS $IS_R")"
assert "impacted-suites listing (abs, unquoted)"        ALLOW "$(is_dec "$IS_TMP" "bash $IS_A/scripts/cr/impacted-suites.sh $IS_R")"
assert "impacted-suites --check, no heredoc"            ALLOW "$(is_dec "$IS_W" "$IS_REL --check $IS_R")"
assert "impacted-suites --check heredoc (rel)"          ALLOW "$(is_dec "$IS_W" "$IS_REL --check $IS_R $IS_HD"$'\n'"$IS_BODY"$'\nIMPACTED_EOF')"
assert "impacted-suites --check heredoc (abs, trailing NL)" ALLOW "$(is_dec "$IS_W" "$IS_ABS --check $IS_R $IS_HD"$'\n'"$IS_BODY"$'\nIMPACTED_EOF\n')"
assert "impacted-suites --check heredoc, no verdicts"   ALLOW "$(is_dec "$IS_W" "$IS_REL --check $IS_R $IS_HD"$'\nIMPACTED_EOF')"
assert "ctl: is extra trailing arg"          PASS "$(is_dec "$IS_W" "$IS_REL $IS_R --shell")"
assert "ctl: is --check after the range"     PASS "$(is_dec "$IS_W" "$IS_REL $IS_R --check")"
assert "ctl: is --runner form"               PASS "$(is_dec "$IS_W" "$IS_REL --runner scripts/x.test.mjs")"
assert "ctl: is ; rm"                        PASS "$(is_dec "$IS_W" "$IS_REL $IS_R; rm -rf x")"
assert "ctl: is && touch"                    PASS "$(is_dec "$IS_W" "$IS_REL $IS_R && touch x")"
assert "ctl: is | tee"                       PASS "$(is_dec "$IS_W" "$IS_REL $IS_R | tee x")"
assert "ctl: is > file"                      PASS "$(is_dec "$IS_W" "$IS_REL $IS_R > x")"
assert "ctl: is \$( in range"                PASS "$(is_dec "$IS_W" "$IS_REL \$(git rev-parse HEAD)..$(printf 'b%.0s' $(seq 40))")"
assert "ctl: is \$( in path"                 PASS "$(is_dec "$IS_W" "bash \"\$(pwd)/scripts/cr/impacted-suites.sh\" $IS_R")"
assert "ctl: is short sha"                   PASS "$(is_dec "$IS_W" "$IS_REL abcdef1..$(printf 'b%.0s' $(seq 40))")"
assert "ctl: is three-dot range"             PASS "$(is_dec "$IS_W" "$IS_REL ${IS_R/../...}")"
assert "ctl: is upper-case hex"              PASS "$(is_dec "$IS_W" "$IS_REL $(printf 'A%.0s' $(seq 40))..$(printf 'b%.0s' $(seq 40))")"
assert "ctl: is ref name range"              PASS "$(is_dec "$IS_W" "$IS_REL origin/main..HEAD")"
assert "ctl: is env prefix"                  PASS "$(is_dec "$IS_W" "BASH_ENV=x $IS_REL $IS_R")"
assert "ctl: is bash flag"                   PASS "$(is_dec "$IS_W" "bash -x scripts/cr/impacted-suites.sh $IS_R")"
assert "ctl: is other scripts/cr script"     PASS "$(is_dec "$IS_W" "bash scripts/cr/other.sh $IS_R")"
assert "ctl: is script outside scripts/cr"   PASS "$(is_dec "$IS_W" "bash scripts/impacted-suites.sh $IS_R")"
assert "ctl: is ./ spelling"                 PASS "$(is_dec "$IS_W" "bash ./scripts/cr/impacted-suites.sh $IS_R")"
assert "ctl: is dot-dot abs path"            PASS "$(is_dec "$IS_W" "bash $IS_W/sub/../scripts/cr/impacted-suites.sh $IS_R")"
assert "ctl: is heredoc without --check"     PASS "$(is_dec "$IS_W" "$IS_REL $IS_R $IS_HD"$'\n'"$IS_BODY"$'\nIMPACTED_EOF')"
assert "ctl: is unquoted heredoc delimiter"  PASS "$(is_dec "$IS_W" "$IS_REL --check $IS_R <<IMPACTED_EOF"$'\n'"$IS_BODY"$'\nIMPACTED_EOF')"
assert "ctl: is <<- heredoc"                 PASS "$(is_dec "$IS_W" "$IS_REL --check $IS_R <<-'IMPACTED_EOF'"$'\n'"$IS_BODY"$'\nIMPACTED_EOF')"
assert "ctl: is command after the heredoc"   PASS "$(is_dec "$IS_W" "$IS_REL --check $IS_R $IS_HD"$'\n'"$IS_BODY"$'\nIMPACTED_EOF\nrm -rf x')"
assert "ctl: is early delimiter then command" PASS "$(is_dec "$IS_W" "$IS_REL --check $IS_R $IS_HD"$'\nIMPACTED_EOF\nrm -rf x\nIMPACTED_EOF')"
assert "ctl: is doubled delimiter, no body"  PASS "$(is_dec "$IS_W" "$IS_REL --check $IS_R $IS_HD"$'\nIMPACTED_EOF\nIMPACTED_EOF')"
assert "ctl: is doubled delimiter after body" PASS "$(is_dec "$IS_W" "$IS_REL --check $IS_R $IS_HD"$'\n'"$IS_BODY"$'\nIMPACTED_EOF\nIMPACTED_EOF')"
assert "ctl: is non-SUITE body line"         PASS "$(is_dec "$IS_W" "$IS_REL --check $IS_R $IS_HD"$'\nrm -rf x\nIMPACTED_EOF')"
assert "ctl: is unterminated heredoc"        PASS "$(is_dec "$IS_W" "$IS_REL --check $IS_R $IS_HD"$'\n'"$IS_BODY")"
assert "ctl: is two commands on two lines"   PASS "$(is_dec "$IS_W" "$IS_REL $IS_R"$'\n'"rm -rf x")"
assert "ctl: is rel from a sub-dir"          PASS "$(is_dec "$IS_W/sub" "$IS_REL $IS_R")"
assert "ctl: is rel from a non-checkout"     PASS "$(is_dec "$IS_TMP" "$IS_REL $IS_R")"
IS_FAKE="$IS_TMP/fake"; mkdir -p "$IS_FAKE/scripts/cr"; cp "$IS_A/scripts/cr/impacted-suites.sh" "$IS_FAKE/scripts/cr/"; isg init -q -b main "$IS_FAKE"
assert "ctl: is same bytes, foreign repo"    PASS "$(is_dec "$IS_FAKE" "$IS_REL $IS_R")"
printf 'echo edited\n' > "$IS_W/scripts/cr/impacted-suites.sh"
assert "ctl: is worktree copy differs (rel)" PASS "$(is_dec "$IS_W" "$IS_REL $IS_R")"
assert "ctl: is worktree copy differs (abs)" PASS "$(is_dec "$IS_TMP" "$IS_ABS $IS_R")"
assert "ctl: is worktree copy differs (--check)" PASS "$(is_dec "$IS_W" "$IS_REL --check $IS_R $IS_HD"$'\n'"$IS_BODY"$'\nIMPACTED_EOF')"
cp "$IS_A/scripts/cr/impacted-suites.sh" "$IS_W/scripts/cr/impacted-suites.sh"
assert "impacted-suites listing, copy restored"     ALLOW "$(is_dec "$IS_W" "$IS_REL $IS_R")"
rm "$IS_W/scripts/cr/impacted-suites.sh"; ln -s "$IS_A/scripts/cr/impacted-suites.sh" "$IS_W/scripts/cr/impacted-suites.sh"
assert "ctl: is worktree copy is a symlink"  PASS "$(is_dec "$IS_W" "$IS_REL $IS_R")"
rm "$IS_W/scripts/cr/impacted-suites.sh"; cp "$IS_A/scripts/cr/impacted-suites.sh" "$IS_W/scripts/cr/impacted-suites.sh"
printf 'echo drift\n' > "$IS_A/scripts/cr/impacted-suites.sh"
assert "ctl: is anchor tree off main's blob" PASS "$(is_dec "$IS_A" "$IS_REL $IS_R")"
isg -C "$IS_A" checkout -q -- scripts/cr/impacted-suites.sh
isg -C "$IS_A" checkout -q --detach
assert "ctl: is anchor HEAD detached"        PASS "$(is_dec "$IS_W" "$IS_REL $IS_R")"
isg -C "$IS_A" checkout -q main
IS_OUT=$(j_bash_cwd "$IS_W" "$IS_REL $IS_R" | env -u HIMMEL_REPO bash "$HOOK" 2>/dev/null)
assert "ctl: is HIMMEL_REPO unset"           PASS "$(grepq "$IS_OUT" '"permissionDecision":"allow"' && echo ALLOW || echo PASS)"
assert "impacted-suites listing, anchor back on main" ALLOW "$(is_dec "$IS_W" "$IS_REL $IS_R")"
is_dec_in() {
    local out
    out=$(cd "$1" && printf '%s' "$2" | HIMMEL_REPO="$IS_A" bash "$HOOK" 2>/dev/null)
    if grepq "$out" '"permissionDecision":"allow"'; then echo ALLOW; else echo PASS; fi
}
IS_DRV="$IS_TMP/drv"; mkdir -p "$IS_DRV"
if ln -s "$IS_W" "$IS_DRV/C:" 2>/dev/null; then
    assert "ctl: is drive C:/ path"              PASS "$(is_dec_in "$IS_DRV" "$(j_bash_cwd "$IS_DRV" "bash C:/scripts/cr/impacted-suites.sh $IS_R")")"
    assert "ctl: is drive quoted backslash path" PASS "$(is_dec_in "$IS_DRV" "$(j_bash_cwd "$IS_DRV" "bash \"C:\\scripts\\cr\\impacted-suites.sh\" $IS_R")")"
    assert "ctl: is drive unquoted backslash"    PASS "$(is_dec_in "$IS_DRV" "$(j_bash_cwd "$IS_DRV" "bash C:\\\\scripts\\\\cr\\\\impacted-suites.sh $IS_R")")"
else
    echo "SKIP is drive rows (cannot create a C: symlink here)"
fi
assert "ctl: is rel, no payload cwd (hook PWD = worktree)" PASS "$(is_dec_in "$IS_W" "$(j_bash "$IS_REL $IS_R")")"
assert "ctl: is rel, relative payload cwd"   PASS "$(is_dec_in "$IS_TMP" "$(j_bash_cwd wt "$IS_REL $IS_R")")"
assert "ctl: is single-quoted path word"     PASS "$(is_dec "$IS_W" "bash 'scripts/cr/impacted-suites.sh' $IS_R")"
assert "ctl: is CRLF heredoc, no final CRLF" PASS "$(is_dec "$IS_W" "$IS_REL --check $IS_R $IS_HD"$'\r\nSUITE scripts/x.sh = PASS\r\nIMPACTED_EOF')"
assert "ctl: is CRLF heredoc"                PASS "$(is_dec "$IS_W" "$IS_REL --check $IS_R $IS_HD"$'\r\nSUITE scripts/x.sh = PASS\r\nIMPACTED_EOF\r\n')"
assert "ctl: is CRLF listing"                PASS "$(is_dec "$IS_W" "$IS_REL $IS_R"$'\r\n')"
assert "ctl: is lone CR in body"             PASS "$(is_dec "$IS_W" "$IS_REL --check $IS_R $IS_HD"$'\nSUITE x = PASS\rrm -rf x\nIMPACTED_EOF')"
assert "ctl: is tab on line 1"               PASS "$(is_dec "$IS_W" "bash"$'\t'"scripts/cr/impacted-suites.sh $IS_R")"
assert "ctl: is control char on line 1"      PASS "$(is_dec "$IS_W" "$IS_REL $IS_R"$'\x01')"
assert "ctl: is backtick in quoted word"     PASS "$(is_dec "$IS_W" "bash \"\`pwd\`/scripts/cr/impacted-suites.sh\" $IS_R")"
assert "ctl: is <( in quoted word"           PASS "$(is_dec "$IS_W" "bash \"<(x)/scripts/cr/impacted-suites.sh\" $IS_R")"
assert "ctl: is >( in quoted word"           PASS "$(is_dec "$IS_W" "bash \">(x)/scripts/cr/impacted-suites.sh\" $IS_R")"
assert "ctl: is glob in path"                PASS "$(is_dec "$IS_W" "bash scripts/cr/impacted-suite?.sh $IS_R")"
IS_BR_COMMA="bash scripts/cr/{impacted-suites,other}.sh $IS_R"
IS_BR_RANGE="bash scripts/cr/impacted-suite{r..s}.sh $IS_R"
IS_BR_NEST="bash scripts/cr/{{impacted-suites,other},x}.sh $IS_R"
IS_BR_CMD="{bash,sh} scripts/cr/impacted-suites.sh $IS_R"
IS_BR_ARG="$IS_REL --check {$IS_R,x}"
IS_BR_KEPT=PASS
case "$IS_BR_COMMA|$IS_BR_RANGE|$IS_BR_NEST|$IS_BR_CMD|$IS_BR_ARG" in
    *'{impacted-suites,other}'*'{r..s}'*'{{impacted-suites,other},x}'*'{bash,sh}'*",x}") IS_BR_KEPT=ALLOW ;;
esac
assert "precondition: brace commands kept literal" ALLOW "$IS_BR_KEPT"
assert "ctl: is brace in path"               PASS "$(is_dec "$IS_W" "$IS_BR_COMMA")"
assert "ctl: is brace range in path"         PASS "$(is_dec "$IS_W" "$IS_BR_RANGE")"
assert "ctl: is nested brace in path"        PASS "$(is_dec "$IS_W" "$IS_BR_NEST")"
assert "ctl: is brace in command word"       PASS "$(is_dec "$IS_W" "$IS_BR_CMD")"
assert "ctl: is brace in argument"           PASS "$(is_dec "$IS_W" "$IS_BR_ARG")"
j_bash_cwd "$IS_W" "$IS_BR_COMMA" > "$IS_TMP/brace.json"
IS_BR_RC=0
HIMMEL_REPO="$IS_A" bash "$HOOK" < "$IS_TMP/brace.json" > "$IS_TMP/brace.out" 2>/dev/null || IS_BR_RC=$?
if grep -qF '{impacted-suites,other}' "$IS_TMP/brace.json"; then IS_BR_RAW=ALLOW; else IS_BR_RAW=PASS; fi
assert "precondition: raw brace payload carries the brace" ALLOW "$IS_BR_RAW"
assert "precondition: raw brace payload hook exited 0" 0 "$IS_BR_RC"
if grep -qF '"permissionDecision":"allow"' "$IS_TMP/brace.out"; then IS_BR_RAW=ALLOW; else IS_BR_RAW=PASS; fi
assert "ctl: is brace in path, raw payload"  PASS "$IS_BR_RAW"
assert "ctl: is trailing &"                  PASS "$(is_dec "$IS_W" "$IS_REL $IS_R &")"
IS_OUT=$(j_bash_cwd "$IS_W" "$IS_REL $IS_R" | HIMMEL_REPO="$IS_W" bash "$HOOK" 2>/dev/null)
assert "ctl: is HIMMEL_REPO = own worktree"  PASS "$(grepq "$IS_OUT" '"permissionDecision":"allow"' && echo ALLOW || echo PASS)"
rm -rf "$IS_TMP"

PJ_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PJ_TMP="$(mktemp -d "${TMPDIR:-/tmp}/pj-anchor.XXXXXX")" || { echo "FAIL mktemp for the peer jobs anchor fixture"; exit 1; }
PJ_A="$PJ_TMP/anchor"; PJ_W="$PJ_TMP/wt"; PJ_BIN="$PJ_TMP/bin"; PJ_CWD="$PJ_TMP/cwd"
mkdir -p "$PJ_A/scripts/peer-bridge" "$PJ_A/scripts/telegram" "$PJ_BIN" "$PJ_CWD" "$PJ_TMP/other"
printf 'export {};\n' > "$PJ_A/scripts/peer-bridge/jobs.ts"
printf 'export {};\n' > "$PJ_A/scripts/telegram/bus.ts"
printf '[test]\n' > "$PJ_A/bunfig.toml"
printf '#!/bin/sh\nexit 0\n' > "$PJ_BIN/bun"; chmod +x "$PJ_BIN/bun"
cp "$PJ_BIN/bun" "$PJ_TMP/other/bun"
isg init -q -b main "$PJ_A"; isg -C "$PJ_A" add -A; isg -C "$PJ_A" commit -qm base
isg -C "$PJ_A" worktree add -q -b feat "$PJ_W"
pj_dec() {
    local out
    out=$(j_bash_cwd "$1" "$2" | HIMMEL_REPO="$PJ_A" PATH="$PJ_BIN:$PATH" bash "$HOOK" 2>/dev/null)
    if grepq "$out" '"permissionDecision":"allow"'; then echo ALLOW; else echo PASS; fi
}
PJ_J="$PJ_A/scripts/peer-bridge/jobs.ts"
PJ="$PJ_BIN/bun $PJ_J"
PJ_SHA="0123456789abcdef0123456789abcdef01234567"
PJ_S1="scripts/hooks/test-x.sh"; PJ_S2="scripts/lib/test_y.v2.sh"
PJ_REQ="$PJ request goomal run-suite --sha $PJ_SHA --suite $PJ_S1"
PJ_TEN=""; for _i in 1 2 3 4 5 6 7 8 9 10; do PJ_TEN="$PJ_TEN --suite $PJ_S1"; done
assert "precondition: peer jobs anchor fixture built" ALLOW "$([ -f "$PJ_W/scripts/peer-bridge/jobs.ts" ] && echo ALLOW || echo PASS)"
PJ_SH_RE=$(sed -n "s|^PJ_SUITE_RE='\\(.*\\)'\$|\\1|p" "$HOOK")
assert "SUITE_PATH_RE: the hook carries a suite regex" ALLOW "$([ -n "$PJ_SH_RE" ] && echo ALLOW || echo "PASS:[$PJ_SH_RE]")"
assert "peer jobs request, one suite"        ALLOW "$(pj_dec "$PJ_CWD" "$PJ_REQ")"
assert "peer jobs request, two suites"       ALLOW "$(pj_dec "$PJ_CWD" "$PJ_REQ --suite $PJ_S2")"
assert "peer jobs request, ten suites"       ALLOW "$(pj_dec "$PJ_CWD" "$PJ request goomal run-suite --sha $PJ_SHA$PJ_TEN")"
assert "peer jobs capacity"                  ALLOW "$(pj_dec "$PJ_CWD" "$PJ capacity goomal")"
assert "peer jobs halt"                      ALLOW "$(pj_dec "$PJ_CWD" "$PJ halt peer-2")"
assert "peer jobs cancel"                    ALLOW "$(pj_dec "$PJ_CWD" "$PJ cancel J7")"
assert "peer jobs show"                      ALLOW "$(pj_dec "$PJ_CWD" "$PJ show J123456789")"
assert "peer jobs list"                      ALLOW "$(pj_dec "$PJ_CWD" "$PJ list")"
assert "peer jobs list --peer"               ALLOW "$(pj_dec "$PJ_CWD" "$PJ list --peer goomal")"
assert "peer jobs list, cwd = anchor root"   ALLOW "$(pj_dec "$PJ_A" "$PJ list")"
assert "ctl: pj approve"                     PASS "$(pj_dec "$PJ_CWD" "$PJ approve J7")"
assert "ctl: pj unknown subcommand"          PASS "$(pj_dec "$PJ_CWD" "$PJ serve goomal")"
assert "ctl: pj no subcommand"               PASS "$(pj_dec "$PJ_CWD" "$PJ")"
assert "ctl: pj PATH-resolved bun"           PASS "$(pj_dec "$PJ_CWD" "bun $PJ_J list")"
assert "ctl: pj relative bun"                PASS "$(pj_dec "$PJ_TMP" "bin/bun $PJ_J list")"
assert "ctl: pj another absolute bun"        PASS "$(pj_dec "$PJ_CWD" "$PJ_TMP/other/bun $PJ_J list")"
assert "ctl: pj relative jobs.ts"            PASS "$(pj_dec "$PJ_A" "$PJ_BIN/bun scripts/peer-bridge/jobs.ts list")"
assert "ctl: pj worktree jobs.ts"            PASS "$(pj_dec "$PJ_CWD" "$PJ_BIN/bun $PJ_W/scripts/peer-bridge/jobs.ts list")"
assert "ctl: pj dot-dot jobs.ts path"        PASS "$(pj_dec "$PJ_CWD" "$PJ_BIN/bun $PJ_A/scripts/../scripts/peer-bridge/jobs.ts list")"
assert "ctl: pj extra argument (list)"       PASS "$(pj_dec "$PJ_CWD" "$PJ list extra")"
assert "ctl: pj extra argument (show)"       PASS "$(pj_dec "$PJ_CWD" "$PJ show J7 J8")"
assert "ctl: pj extra argument (capacity)"   PASS "$(pj_dec "$PJ_CWD" "$PJ capacity goomal goomal")"
assert "ctl: pj extra argument (request)"    PASS "$(pj_dec "$PJ_CWD" "$PJ_REQ extra")"
assert "ctl: pj eleven suites"               PASS "$(pj_dec "$PJ_CWD" "$PJ request goomal run-suite --sha $PJ_SHA$PJ_TEN --suite $PJ_S1")"
assert "ctl: pj request without --sha"       PASS "$(pj_dec "$PJ_CWD" "$PJ request goomal run-suite $PJ_SHA --suite $PJ_S1")"
assert "ctl: pj request, no suite"           PASS "$(pj_dec "$PJ_CWD" "$PJ request goomal run-suite --sha $PJ_SHA")"
assert "ctl: pj peer name upper-case"        PASS "$(pj_dec "$PJ_CWD" "$PJ capacity Goomal")"
assert "ctl: pj peer name too long"          PASS "$(pj_dec "$PJ_CWD" "$PJ capacity a23456789012345678901234567890123")"
assert "ctl: pj sha 39 hex"                  PASS "$(pj_dec "$PJ_CWD" "$PJ request goomal run-suite --sha ${PJ_SHA%?} --suite $PJ_S1")"
assert "ctl: pj sha upper-case"              PASS "$(pj_dec "$PJ_CWD" "$PJ request goomal run-suite --sha 0123456789ABCDEF0123456789abcdef01234567 --suite $PJ_S1")"
assert "ctl: pj suite outside scripts/"      PASS "$(pj_dec "$PJ_CWD" "$PJ request goomal run-suite --sha $PJ_SHA --suite lib/x.sh")"
assert "ctl: pj suite with dot-dot"          PASS "$(pj_dec "$PJ_CWD" "$PJ request goomal run-suite --sha $PJ_SHA --suite scripts/../x.sh")"
assert "ctl: pj job without J"               PASS "$(pj_dec "$PJ_CWD" "$PJ cancel 7")"
assert "ctl: pj job ten digits"              PASS "$(pj_dec "$PJ_CWD" "$PJ cancel J1234567890")"
printf '[test]\npreload = ["./x.ts"]\n' > "$PJ_CWD/bunfig.toml"
assert "ctl: pj cwd bunfig.toml differs"     PASS "$(pj_dec "$PJ_CWD" "$PJ list")"
rm "$PJ_CWD/bunfig.toml"; ln -s "$PJ_A/bunfig.toml" "$PJ_CWD/bunfig.toml"
assert "ctl: pj cwd bunfig.toml symlink"     PASS "$(pj_dec "$PJ_CWD" "$PJ list")"
rm "$PJ_CWD/bunfig.toml"; : > "$PJ_CWD/.env.local"
assert "ctl: pj cwd .env file"               PASS "$(pj_dec "$PJ_CWD" "$PJ list")"
rm "$PJ_CWD/.env.local"
assert "peer jobs list, cwd restored"        ALLOW "$(pj_dec "$PJ_CWD" "$PJ list")"
assert "ctl: pj relative payload cwd"        PASS "$(pj_dec "cwd" "$PJ list")"
printf 'export {}; // edited\n' > "$PJ_A/scripts/peer-bridge/jobs.ts"
assert "ctl: pj anchor jobs.ts off main"     PASS "$(pj_dec "$PJ_CWD" "$PJ list")"
isg -C "$PJ_A" checkout -q -- scripts/peer-bridge/jobs.ts
printf 'export {}; // edited\n' > "$PJ_A/scripts/telegram/bus.ts"
assert "ctl: pj anchor module off main"      PASS "$(pj_dec "$PJ_CWD" "$PJ list")"
isg -C "$PJ_A" checkout -q -- scripts/telegram/bus.ts
printf '[test]\n# edited\n' > "$PJ_A/bunfig.toml"
assert "ctl: pj anchor bunfig.toml off main" PASS "$(pj_dec "$PJ_CWD" "$PJ list")"
isg -C "$PJ_A" checkout -q -- bunfig.toml
: > "$PJ_A/scripts/peer-bridge/chain.tsx"
assert "ctl: pj untracked module file"       PASS "$(pj_dec "$PJ_CWD" "$PJ list")"
rm "$PJ_A/scripts/peer-bridge/chain.tsx"
isg -C "$PJ_A" checkout -q --detach
assert "ctl: pj anchor HEAD detached"        PASS "$(pj_dec "$PJ_CWD" "$PJ list")"
isg -C "$PJ_A" checkout -q main
PJ_OUT=$(j_bash_cwd "$PJ_CWD" "$PJ list" | env -u HIMMEL_REPO PATH="$PJ_BIN:$PATH" bash "$HOOK" 2>/dev/null)
assert "ctl: pj HIMMEL_REPO unset"           PASS "$(grepq "$PJ_OUT" '"permissionDecision":"allow"' && echo ALLOW || echo PASS)"
PJ_OUT=$(j_bash_cwd "$PJ_CWD" "$PJ_BIN/bun $PJ_W/scripts/peer-bridge/jobs.ts list" | HIMMEL_REPO="$PJ_W" PATH="$PJ_BIN:$PATH" bash "$HOOK" 2>/dev/null)
assert "ctl: pj HIMMEL_REPO = a worktree"    PASS "$(grepq "$PJ_OUT" '"permissionDecision":"allow"' && echo ALLOW || echo PASS)"
assert "peer jobs list, anchor back on main" ALLOW "$(pj_dec "$PJ_CWD" "$PJ list")"
printf 'pj\tallow\t%s\n' "$PJ_REQ --suite $PJ_S2" "$PJ halt goomal" "$PJ show J7" "$PJ list --peer goomal" > "$PJ_TMP/seeds.txt"
python3 "$PJ_ROOT/scripts/eval/guard-corpus/gen" --seeds-file "$PJ_TMP/seeds.txt" -o "$PJ_TMP/corpus.jsonl"
PJ_GEN_N=0
while IFS=$'\t' read -r _t _c; do
    PJ_GEN_N=$((PJ_GEN_N + 1))
    _c=$(printf '%s' "$_c" | jq -r '.')
    if [ "$_t" = identity ]; then _e=ALLOW; else _e=PASS; fi
    assert "gen $_t: ${_c%% *} … ${_c##* }" "$_e" "$(pj_dec "$PJ_CWD" "$_c")"
done < <(jq -r 'select(.family == "pj") | [.transform, (.tool_input.command | tojson)] | @tsv' "$PJ_TMP/corpus.jsonl")
assert "precondition: gen wrote 4 seeds x 19 transforms" ALLOW "$([ "$PJ_GEN_N" -eq 76 ] && echo ALLOW || echo "PASS:$PJ_GEN_N")"
rm -rf "$PJ_TMP"

assert "sort brace -o/F split"        PASS "$(decide "$(j_bash 'sort {-o,F} f')")"
assert "sort param-default -o"        PASS "$(decide "$(j_bash 'sort ${X:--o/tmp/p} f')")"
assert "sort brace compress-program"  PASS "$(decide "$(j_bash 'sort {--compress-program=sh,f}')")"
assert "find brace -delete/-print"    PASS "$(decide "$(j_bash 'find . {-delete,-print}')")"
assert "sort plain still ALLOW"       ALLOW "$(decide "$(j_bash 'sort f')")"
assert "find -name still ALLOW"       ALLOW "$(decide "$(j_bash "find . -name '*.md'")")"
assert "quoted literal brace ALLOW"   ALLOW "$(decide "$(j_bash "echo '{a,b}'")")"
assert "sort quoted literal brace"    ALLOW "$(decide "$(j_bash "sort '{a,b}' f")")"

assert "rootwalk \$X quoted survives cook-fail" DENY "$(decide "$(j_bash 'find / -name "$X"')")"
assert "rootwalk \$X unquoted survives cook-fail" DENY "$(decide "$(j_bash 'find / -name $X')")"
assert "rootwalk \${X} survives cook-fail" DENY "$(decide "$(j_bash 'find / -name ${X}')")"
assert "rootwalk \$f in -newer survives cook-fail" DENY "$(decide "$(j_bash 'find / -newer $f')")"
assert "rootwalk loop-variable survives cook-fail" DENY "$(decide "$(j_bash 'for f in a b; do find / -name $f; done')")"
assert "rootwalk \$Y after -o survives cook-fail" DENY "$(decide "$(j_bash 'find / -name x -o -name $Y')")"
assert "rootwalk \$N maxdepth-value survives cook-fail" DENY "$(decide "$(j_bash 'find / -maxdepth $N -name x')")" # gnu-ok: fixture string fed to the hook under test, never executed as a shell command
assert "rootwalk brace maxdepth-value survives cook-fail" DENY "$(decide "$(j_bash 'find / -maxdepth {1,2} -name x')")" # gnu-ok: fixture string fed to the hook under test, never executed as a shell command
assert "rootwalk brace path-operand survives cook-fail" DENY "$(decide "$(j_bash 'find / -name *.{md,txt}')")"
assert "rootwalk \$(...)  still DENY"  DENY "$(decide "$(j_bash 'find / -iname $(hostname)')")"

assert "sort -* glob"                 PASS "$(decide "$(j_bash 'sort -* f')")"
assert "sort ?o glob"                 PASS "$(decide "$(j_bash 'sort ?o f')")"
assert "sort [-]o glob"               PASS "$(decide "$(j_bash 'sort [-]o f')")"
assert "sort bare * glob"             PASS "$(decide "$(j_bash 'sort *')")"
assert "sort *.txt glob"              PASS "$(decide "$(j_bash 'sort *.txt')")"
assert "find . -* glob"               PASS "$(decide "$(j_bash 'find . -*')")"
assert "find -name x -o -* glob"      PASS "$(decide "$(j_bash 'find . -name x -o -*')")"
assert "find bare * glob"             PASS "$(decide "$(j_bash 'find *')")"
assert "tree -* glob"                 PASS "$(decide "$(j_bash 'tree -*')")"
assert "base64 -* glob"               PASS "$(decide "$(j_bash 'base64 -*')")"
assert "find quoted glob still ALLOW" ALLOW "$(decide "$(j_bash "find . -name '*.md'")")"
assert "sort quoted glob still ALLOW" ALLOW "$(decide "$(j_bash "sort '-*' f")")"

assert "glob-qualifier exec f(e:...)"  PASS "$(decide "$(j_bash "cat f(e:'touch /tmp/x':)")")"
assert "glob-qualifier plus f(+cmd)"   PASS "$(decide "$(j_bash 'cat f(+cmd)')")"
assert "glob-qualifier dot *(.)"       PASS "$(decide "$(j_bash 'ls *(.)')")"
assert "grouping-glob sort (-)oX"      PASS "$(decide "$(j_bash 'sort (-)oX f')")"
assert "grouping (a|b) word"           PASS "$(decide "$(j_bash 'cat (a|b)')")"
assert "glob-qualifier grep f(N)"      PASS "$(decide "$(j_bash 'grep x f(N)')")"
assert "quoted paren in grep pattern"  ALLOW "$(decide "$(j_bash "grep '(' f")")"
assert "quoted paren in dquote arg"    ALLOW "$(decide "$(j_bash 'grep "a(b)" f')")"
assert "escaped paren"                 ALLOW "$(decide "$(j_bash 'echo \(')")"
assert "cmd-subst paren still PASS"    PASS "$(decide "$(j_bash 'cat "$(pwd)/f"')")"
assert "plain cat README still ALLOW"  ALLOW "$(decide "$(j_bash 'cat README.md')")"
assert "plain git log still ALLOW"     ALLOW "$(decide "$(j_bash 'git log --oneline -1')")"

assert "param-flag (e) exec via char-code \$(" PASS "$(decide "$(j_bash 'echo "${(e)${:-${(#):-36}${(#):-40}touch PWN${(#):-41}}}"')")"
assert "param-flag (e) quoted"         PASS "$(decide "$(j_bash 'cat "${(e)X}"')")"
assert "param-flag (%) quoted"         PASS "$(decide "$(j_bash 'ls "${(%):-%x}"')")"
assert "param-flag through git log --" PASS "$(decide "$(j_bash 'git log -- "${(e)X}"')")"
assert "dollar-eq splits through quotes"      PASS "$(decide "$(j_bash 'ls "$=x"')")"
assert "dollar-brace-eq splits through quotes" PASS "$(decide "$(j_bash 'ls "${=x}"')")"
assert "param-flag (~) quoted stays ALLOW"    ALLOW "$(decide "$(j_bash 'echo "${~x}"')")"
assert "backslash-newline \$( regression" PASS "$(decide "$(j_bash "echo \$\\"$'\n''(touch PWN)')")"
assert "single-quoted literal \${( (accepted false refusal)" PASS "$(decide "$(j_bash "grep '\${(' f")")"
assert "backslash-newline \$= regression" PASS "$(decide "$(j_bash "ls \"\$\\"$'\n''=x"')")"
assert "escaped-backslash-newline stays PASS (J1370A finding 1a)" PASS "$(decide "$(j_bash "echo \\\\"$'\n'"touch PWN")")"
assert "escaped-backslash-newline w/ prior word stays PASS (finding 1b)" PASS "$(decide "$(j_bash "echo a\\\\"$'\n'"touch PWN")")"
assert "escaped-backslash-newline via cat/rm stays PASS (finding 1c)" PASS "$(decide "$(j_bash "cat f \\\\"$'\n'"rm -rf x")")"
assert "double escaped-backslash-newline stays PASS (finding 1d)" PASS "$(decide "$(j_bash "echo \\\\"$'\n'"\\\\"$'\n'"touch PWN")")"
assert "genuine single-backslash continuation still ALLOW" ALLOW "$(decide "$(j_bash "echo a \\"$'\n'"b")")"
assert "odd(3) backslash-newline leaves real separator visible (codex-1)" PASS "$(decide "$(j_bash "echo hi\\\\\\"$'\n'"; touch PWN")")"
assert "apostrophe inside dquotes no longer blocks fold (codex-1 round 6)" PASS "$(decide "$(j_bash "echo \"'\$\\"$'\n'"(touch PWN)\"")")"
assert "escaped dquote no longer mistoggles state (codex-1 round 7)" PASS "$(decide "$(j_bash "echo \"\\\"'\$\\"$'\n'"(touch PWN)\"")")"
assert "echo \${HOME} still ALLOW"     ALLOW "$(decide "$(j_bash 'echo "${HOME}"')")"
assert "echo \$PWD still ALLOW"        ALLOW "$(decide "$(j_bash 'echo "$PWD"')")"

assert "backslash-newline in a plain comment stays PASS" PASS "$(decide "$(j_bash "echo hi # x \\"$'\n'"touch PWN")")"
assert "backslash-newline in a comment inside a compound stays PASS" PASS "$(decide "$(j_bash "ls -la && echo ok # x \\"$'\n'"touch PWN2")")"
assert "backslash-newline after a QUOTED # (real comment follows) stays PASS" PASS "$(decide "$(j_bash "echo \"#\" # cmt \\"$'\n'"touch PWN3")")"
assert "backslash-newline in a comment, CRLF, stays PASS" PASS "$(decide "$(j_bash "echo hi # x \\"$'\r\n'"touch PWN4")")"
assert "odd(3) trailing backslashes in a comment stays PASS" PASS "$(decide "$(j_bash "echo hi # x \\\\\\"$'\n'"touch PWN5")")"
assert "quoted # does not block a real continuation"      ALLOW "$(decide "$(j_bash "echo \"a # b\" \\"$'\n'"echo c")")"
assert "\$# does not block a real continuation"            ALLOW "$(decide "$(j_bash "echo \$# \\"$'\n'"echo c")")"
assert "\${#x} does not block a real continuation"          ALLOW "$(decide "$(j_bash "echo \${#x} \\"$'\n'"echo c")")"
assert "mid-word # does not block a real continuation"     ALLOW "$(decide "$(j_bash "echo foo#bar \\"$'\n'"echo c")")"

assert "; after a comment start still splits the segment"  PASS "$(decide "$(j_bash 'echo hi #x; touch MARKER')")"
assert "&& after a comment start still splits the segment" PASS "$(decide "$(j_bash 'echo hi #x && touch M')")"
assert "| after a comment start still splits the segment"  PASS "$(decide "$(j_bash 'echo hi #x | sh')")"
assert "& after a comment start still splits the segment"  PASS "$(decide "$(j_bash 'echo hi #x & touch M')")"

assert "dquote inside a comment does not mask the next newline (codex-1)" PASS "$(decide "$(j_bash "echo hi #say \"x"$'\n'"touch MARKER\"")")"
assert "squote inside a comment does not mask the next newline (codex-1)" PASS "$(decide "$(j_bash "echo hi #it's fine"$'\n'"touch MARKER'")")"

assert "find brace-expanded root DENY" DENY "$(decide "$(j_bash 'find {/,.} -name x')")"
assert "find brace-expanded // root DENY" DENY "$(decide "$(j_bash 'find {//,.} -name x')")"
assert "find brace-expanded /// root DENY" DENY "$(decide "$(j_bash 'find {///,.} -name x')")"
assert "find brace-expanded /. root DENY" DENY "$(decide "$(j_bash 'find {/.,a} -name x')")"
assert "find brace non-root stays PASS" PASS "$(decide "$(j_bash 'find {a,b} -name x')")"
assert "find brace maxdepth-value unaffected" DENY "$(decide "$(j_bash 'find / -maxdepth {1,2} -name x')")" # gnu-ok: fixture string fed to the hook under test, never executed as a shell command

assert "plain backslash+CRLF hides a second command"        PASS "$(decide "$(j_bash "echo hi \\"$'\r\n'"touch PWN10")")"
assert "compound prefix, backslash+CRLF hides a second command" PASS "$(decide "$(j_bash "ls -la && echo hi \\"$'\r\n'"touch PWN11")")"
assert "backslash+CRLF after a prior # comment line"        PASS "$(decide "$(j_bash "echo hi # cmt"$'\n'"echo ok \\"$'\r\n'"touch PWN12")")"
assert "even(2) backslash run + CRLF: still no continuation" PASS "$(decide "$(j_bash "echo hi\\\\\\"$'\r\n'"touch PWN13")")"
assert "odd(3) backslash run + CRLF: still no continuation"  PASS "$(decide "$(j_bash "echo hi\\\\\\\\\\"$'\r\n'"touch PWN14")")"
assert "lone CR (no LF) is untouched by fold_crlf, no exploit" ALLOW "$(decide "$(j_bash "echo hi \\"$'\r'"touch PWN15")")"
assert "genuine LF-only continuation still ALLOW"            ALLOW "$(decide "$(j_bash "echo a \\"$'\n'"echo b")")"

assert "win-jq: crafted \\+CRLF join still PASS (destructive join blocked)" \
    PASS "$(decide_win "$(j_bash "find . \\"$'\n'"echo -delete")")"
assert "native jq: same payload, unaffected by win-jq detection, stays PASS" \
    PASS "$(decide "$(j_bash "find . \\"$'\n'"echo -delete")")"
assert "win-jq: genuine continuation still ALLOW" \
    ALLOW "$(decide_win "$(j_bash "git status \\"$'\n'"  --help")")"
assert "win-jq: CR-free command unaffected" \
    ALLOW "$(decide_win "$(j_bash 'git log --oneline -1')")"

assert "escaped amp, 1 backslash: touch M hidden (HIDDEN-RAN)" \
    PASS "$(decide "$(j_bash 'echo hi \&& touch M')")"
assert "escaped amp, 1 backslash, glued (HIDDEN-RAN)" \
    PASS "$(decide "$(j_bash 'echo hi \&&touch M')")"
assert "escaped amp, odd (3) backslashes: still escapes (HIDDEN-RAN)" \
    PASS "$(decide "$(j_bash 'echo hi \\\&& touch M')")"
assert "escaped amp, even (2) backslashes: real && (HIDDEN-RAN, pre-existing PASS)" \
    PASS "$(decide "$(j_bash 'echo hi \\&& touch M')")"
assert "both amps escaped: literal, no hidden run (falls through)" \
    PASS "$(decide "$(j_bash 'echo a\&\&b touch M')")"
assert "escaped semicolon: literal, no hidden run (control)" \
    ALLOW "$(decide "$(j_bash 'echo hi \; touch M')")"
assert "escaped pipe: literal, no hidden run (control)" \
    ALLOW "$(decide "$(j_bash 'echo hi \| touch M')")"
assert "single-quoted backslash before real &&: visible chain (control)" \
    PASS "$(decide "$(j_bash "echo 'x\\'&& touch M")")"
assert "double-quoted backslash before real &&: visible chain (control)" \
    PASS "$(decide "$(j_bash 'echo "x\\"&& touch M')")"
assert "2>&1 fd-dup still safe post-fix"   ALLOW "$(decide "$(j_bash 'grep x f 2>&1 | head')")"
assert "amp-redirect &>devnull still safe post-fix" ALLOW "$(decide "$(j_bash 'grep x f &>/dev/null')")"

assert "fd-dup >&2 + lone CR writes a junk file (must not ALLOW)" \
    PASS "$(decide "$(j_bash "grep x f >&2"$'\r')")"
assert "fd-dup >&2 + CR then a second line (must not ALLOW)" \
    PASS "$(decide "$(j_bash "grep x f >&2"$'\r'"echo y")")"
assert "fd-dup 2>&1 + lone CR is ambiguous, not a real fd-dup (must not ALLOW)" \
    PASS "$(decide "$(j_bash "grep x f 2>&1"$'\r')")"
assert "fd-dup >&2, no CR, still ALLOW (control)" \
    ALLOW "$(decide "$(j_bash 'grep x f >&2')")"
assert "fd-dup 2>&1, no CR, still ALLOW (control)" \
    ALLOW "$(decide "$(j_bash 'grep x f 2>&1')")"
assert "fd-dup >&- + CR stays PASS (pre-existing, pin)" \
    PASS "$(decide "$(j_bash "grep x f >&-"$'\r')")"

assert "fd-dup >&2 + lone CR, CRLF-shim rendering (must not ALLOW)" \
    PASS "$(decide_win "$(j_bash "grep x f >&2"$'\r')")"
assert "fd-dup 2>&1 + lone CR, CRLF-shim rendering (must not ALLOW)" \
    PASS "$(decide_win "$(j_bash "grep x f 2>&1"$'\r')")"

assert "ordinary >&2, no CR, still ALLOW under CRLF-shim (J1397A finding 1)" \
    ALLOW "$(decide_win "$(j_bash 'echo "msg" >&2')")"
assert "ordinary 2>&1, no CR, still ALLOW under CRLF-shim (J1397A finding 1)" \
    ALLOW "$(decide_win "$(j_bash 'ls 2>&1')")"

assert "escaped \\>&1 before fd-dup &: not falsely ALLOW/DENY" \
    PASS "$(decide "$(j_bash 'grep x f 2\>&1 | head')")"
assert "escaped \\>&2: not falsely ALLOW/DENY" \
    PASS "$(decide "$(j_bash 'grep x f \>&2 | head')")"

assert "fd-dup 2>&1 + TAB boundary: ALLOW under GNU sed (control)" \
    ALLOW "$(decide "$(j_bash "grep x f 2>&1"$'\t'"| head")")"
assert "fd-dup 2>&1 + TAB boundary: ALLOW under POSIX sed too (J1397A finding 2)" \
    ALLOW "$(decide_posix "$(j_bash "grep x f 2>&1"$'\t'"| head")")"
assert "word-glued >&2nd.txt: PASS under GNU sed (control)" \
    PASS "$(decide "$(j_bash 'grep x f >&2nd.txt')")"
assert "word-glued >&2nd.txt: PASS under POSIX sed too (J1397A finding 3)" \
    PASS "$(decide_posix "$(j_bash 'grep x f >&2nd.txt')")"

assert "fd-dup >&2 + backslash-escaped CR writes a junk file (must not ALLOW)" \
    PASS "$(decide "$(j_bash "grep x f >&2\\"$'\r')")"
assert "fd-dup >&2 + trailing backslash writes a junk file (must not ALLOW)" \
    PASS "$(decide "$(j_bash "grep x f >&2\\")")"
assert "uniq 2nd positional via escaped bare & writes a junk file (must not ALLOW)" \
    PASS "$(decide "$(j_bash 'uniq -c f \&')")"
assert "uniq 2nd positional via escaped & inside a word writes a junk file (must not ALLOW)" \
    PASS "$(decide "$(j_bash 'uniq -c f a\&\&b')")"
assert "escaped & as a grep operand also falls through (uniform, not uniq-specific)" \
    PASS "$(decide "$(j_bash 'grep x f\&')")"
assert "escaped & inside double quotes is a plain quoted char: still ALLOW (control)" \
    ALLOW "$(decide "$(j_bash 'grep "a\&b" f')")"
assert "single-quoted backslash-& is literal: still ALLOW (control)" \
    ALLOW "$(decide "$(j_bash "grep 'a\\&b' f")")"
assert "fd-dup >&2, no escape, still ALLOW (control)" \
    ALLOW "$(decide "$(j_bash 'grep x f >&2')")"
assert "fd-dup 2>&1, no escape, still ALLOW (control)" \
    ALLOW "$(decide "$(j_bash 'grep x f 2>&1')")"
assert "uniq single positional (no 2nd/output arg) still ALLOW (control)" \
    ALLOW "$(decide "$(j_bash 'uniq -c f')")"
assert "a plain backslash-escaped & INSIDE quotes still ALLOW (control)" \
    ALLOW "$(decide "$(j_bash 'grep "\&" f')")"

BR_ROWS='git log {--output=/tmp/PWN,-1}
git log {--output,PWN} -1
git log {--output=/tmp/brace\ proof,-1}
git log --{output,x}=PWN
git log --outpu{t..t}=PWN
git log {{--output=PWN,a},b}
git log "--out"{put=PWN,x}
git log {--output=PWN,"-1"}
git grep {-Otouch_PWN,x}
git grep -{O,e}touch_PWN x
git diff {--ext-diff,HEAD}
git show {--textconv,HEAD}
gh pr view {--web,1}
gh pr view --{web,x}
cat {a,b}
ls {a..c}
for f in {--output=PWN,-1}; do cat f; done
cat a && git log {--output=PWN,-1}'
while IFS= read -r BR_CMD; do
    case "$BR_CMD" in *'{'*'}'*) BR_KEPT=ALLOW ;; *) BR_KEPT=PASS ;; esac
    assert "precondition: brace row kept literal: $BR_CMD" ALLOW "$BR_KEPT"
    assert "brace-hidden word never ALLOW: $BR_CMD" PASS "$(decide "$(j_bash "$BR_CMD")")"
done <<EOF
$BR_ROWS
EOF
BR_TMP="$(mktemp -d "${TMPDIR:-/tmp}/aasb-brace.XXXXXX")" || exit 1
BR_CMD='git log {--output=/tmp/PWN,-1}'
j_bash "$BR_CMD" > "$BR_TMP/brace.json"
BR_RC=0
bash "$HOOK" < "$BR_TMP/brace.json" > "$BR_TMP/brace.out" 2>/dev/null || BR_RC=$?
if grep -qF '{--output=/tmp/PWN,-1}' "$BR_TMP/brace.json"; then BR_RAW=ALLOW; else BR_RAW=PASS; fi
assert "precondition: raw git brace payload carries the brace" ALLOW "$BR_RAW"
assert "precondition: raw git brace payload hook exited 0" 0 "$BR_RC"
BR_G=0
grep -qF '"permissionDecision":"allow"' "$BR_TMP/brace.out" || BR_G=$?
case "$BR_G" in 0) BR_RAW=ALLOW ;; 1) BR_RAW=PASS ;; *) BR_RAW=ERROR ;; esac
assert "git log brace --output, raw payload" PASS "$BR_RAW"
rm -rf "$BR_TMP"
assert "git log quoted brace still ALLOW"     ALLOW "$(decide "$(j_bash "git log '{--output=PWN,-1}'")")"
BR_DQ=$(j_bash 'git log "{--output=PWN,-1}"')
assert "git log dq brace still ALLOW"         ALLOW "$(decide "$BR_DQ")"
assert "git log escaped brace still ALLOW"    ALLOW "$(decide "$(j_bash 'git log \{--output=PWN,-1\}')")"
assert "git log quoted comma still ALLOW"     ALLOW "$(decide "$(j_bash 'git log {a",b"}')")"
assert "git log reflog selector still ALLOW"  ALLOW "$(decide "$(j_bash 'git log -1 HEAD@{1}')")"
assert "git show stash@{0} still ALLOW"       ALLOW "$(decide "$(j_bash 'git show stash@{0}')")"
assert "git log range still ALLOW"            ALLOW "$(decide "$(j_bash 'git log main@{1}..HEAD')")"
assert "brace group still ALLOW"              ALLOW "$(decide "$(j_bash '{ git status; git log -1; }')")"
assert "plain git log still ALLOW"            ALLOW "$(decide "$(j_bash 'git log --oneline -5')")"
assert "plain gh pr view still ALLOW"         ALLOW "$(decide "$(j_bash 'gh pr view 1')")"
BR_CR='git log {--output=/tmp/PWN,-1,--,'$'\r''}'
BR_FF='git log {--output=/tmp/PWN,-1'$'\f''}'
BR_VT='git log {-1,--output=/tmp/PWN'$'\v''}'
assert "brace word with raw CR never ALLOW" PASS "$(decide "$(j_bash "$BR_CR")")"
assert "brace word with raw FF never ALLOW" PASS "$(decide "$(j_bash "$BR_FF")")"
assert "brace word with raw VT never ALLOW" PASS "$(decide "$(j_bash "$BR_VT")")"
assert "raw FF outside any brace never ALLOW" PASS "$(decide "$(j_bash 'git log -1'$'\f')")"
assert "CR-joined --output word never ALLOW" PASS "$(decide "$(j_bash 'git log -1'$'\r''--output=/tmp/x')")"
assert "CR-joined -c word never ALLOW" PASS "$(decide "$(j_bash 'git -c'$'\r''core.pager=x log')")"
assert "win-jq: multi-line CRLF command still ALLOW" \
    ALLOW "$(decide_win "$(j_bash 'git status'$'\n''git log -1')")"

NODE_ROWS='node --require=./x.js scripts/jira/dist/index.js list
node --import=./x.mjs scripts/jira/dist/index.js list
node --loader=./x.mjs scripts/jira/dist/index.js list
node --experimental-loader=./x.mjs scripts/jira/dist/index.js list
node --eval=code scripts/jira/dist/index.js list
node --print=code scripts/jira/dist/index.js list
node --env-file=./x.env scripts/jira/dist/index.js list
node --openssl-config=./x.cnf scripts/jira/dist/index.js list'
while IFS= read -r NODE_CMD; do
    assert "node code-loading flag never ALLOW: $NODE_CMD" PASS "$(decide "$(j_bash "$NODE_CMD")")"
done <<EOF
$NODE_ROWS
EOF

CL_ROWS='git grep -iOtouch_PWN x
git grep -nOtouch_PWN x
git log --outp=/tmp/PWN -1
git log --out /tmp/PWN
git diff --ext HEAD
git diff --ext-d HEAD
git show --textc HEAD
git show --filt HEAD
git grep --open-files=touch_PWN x
git grep --open x
git log "--output=/tmp/PWN" -1
git log '"'"'--output'"'"'=/tmp/PWN -1
git log --"output"=/tmp/PWN
git log \--output=/tmp/PWN
git diff "--ext-diff"
git show '"'"'--textconv'"'"' HEAD
git grep -"O"touch_PWN x
git grep --"open-files-in-pager"=touch_PWN x
git show "--filters" HEAD
git --"exec-path"=/tmp log
git -"C" status push
git log *
git grep x ?x -- a
gh pr view 1 -wR o/r
gh pr view -cw 1
gh pr view 1 --we
gh pr view 1 "--web"
gh pr view 1 '"'"'-w'"'"'
gh pr view 1 \-\-web
gh pr view 1 --"web"
gh pr list *
xxd -rp in
xxd -revers in
xxd --r in
file -bC -m magic
file -zC x
tree -ao out
base64 -io out
git log ""*
git log "-"*
gh pr view 1 ""*
git log --grep -- *
git grep -e -- *
gh pr view 1 -- *
git -C p* status
git --git-dir g* log
git --work-tree w* show
git -C "p"* diff
git symbolic-ref H*'
while IFS= read -r CL_CMD; do
    assert "cluster/abbrev/quoted flag or leading glob never ALLOW: $CL_CMD" PASS "$(decide "$(j_bash "$CL_CMD")")"
done <<EOF
$CL_ROWS
EOF
git -C "$FWL_REPO" checkout -q feat/x
CL_FWL_ROWS='git push -uf --force-with-lease origin feat/x
git push -fv --force-with-lease
git push --force-with-lease --forc origin feat/x
git push --force-with-lease "--force" origin feat/x
git push --force-with-lease '"'"'-f'"'"' origin feat/x
git push --force-with-lease \-f origin feat/x
git push --force-with-lease origin "main"
git push --force-with-lease origin '"'"'HEAD:main'"'"'
git push --force-with-lease origin *
git push --force-with-lease origin ""*
git push --force-with-lease origin -- *
git push --force-with-lease origin +*
git push --force-with-lease origin HEAD:*
git push --force-with-lease origin m?in'
while IFS= read -r CL_CMD; do
    assert "lease push cluster/abbrev/quoted force, quoted main or glob never ALLOW: $CL_CMD" PASS "$(decide_in "$FWL_REPO" "$(j_bash "$CL_CMD")")"
done <<EOF
$CL_FWL_ROWS
EOF
assert "git log -5 still ALLOW"            ALLOW "$(decide "$(j_bash 'git log -5')")"
assert "git status still ALLOW"            ALLOW "$(decide "$(j_bash 'git status')")"
assert "gh pr view 1 still ALLOW"          ALLOW "$(decide "$(j_bash 'gh pr view 1')")"
assert "git diff --text still ALLOW"       ALLOW "$(decide "$(j_bash 'git diff --text HEAD')")"
assert "git diff -- dir glob still ALLOW"  ALLOW "$(decide "$(j_bash 'git diff -- scripts/*.sh')")"
assert "git log quoted grep still ALLOW"   ALLOW "$(decide "$(j_bash 'git log --grep="a b" -3')")"
assert "gh pr checks --watch still ALLOW"  ALLOW "$(decide "$(j_bash 'gh pr checks 1 --watch')")"
assert "xxd -ps still ALLOW"               ALLOW "$(decide "$(j_bash 'xxd -ps in')")"
assert "lease push literal still ALLOW"    ALLOW "$(decide_in "$FWL_REPO" "$(j_bash 'git push --force-with-lease origin feat/x')")"

assert "git --attr-source sep value falls through"   PASS  "$(decide "$(j_bash 'git --attr-source log branch -D foo')")"
assert "git --attr-source= joined falls through"     PASS  "$(decide "$(j_bash 'git --attr-source=HEAD log -1')")"
assert "git unknown global falls through"            PASS  "$(decide "$(j_bash 'git --list-cmds log -1')")"
assert "lease push unknown-value global falls through" PASS "$(decide_in "$FWL_REPO" "$(j_bash 'git --attr-source push --force-with-lease origin feat/x')")"
assert "gh pr -R value shifts verb falls through"    PASS  "$(decide "$(j_bash 'gh pr -R view merge 1')")"
assert "gh pr --repo value shifts verb falls through" PASS "$(decide "$(j_bash 'gh pr --repo view merge 1')")"
assert "gh flag before group falls through"          PASS  "$(decide "$(j_bash 'gh -R pr view merge 1')")"
assert "gh --hostname before group falls through"    PASS  "$(decide "$(j_bash 'gh --hostname h pr view 1')")"
assert "git --no-pager log still ALLOW"              ALLOW "$(decide "$(j_bash 'git --no-pager log -1')")"
assert "git --git-dir x log still ALLOW"             ALLOW "$(decide "$(j_bash 'git --git-dir x log')")"
assert "git --no-advice -P status still ALLOW"       ALLOW "$(decide "$(j_bash 'git --no-advice -P status')")"
assert "gh pr view 1 -R o/r still ALLOW"             ALLOW "$(decide "$(j_bash 'gh pr view 1 -R o/r')")"
assert "gh pr list --repo o/r still ALLOW"           ALLOW "$(decide "$(j_bash 'gh pr list --repo o/r')")"
assert "lease push --no-pager still ALLOW"           ALLOW "$(decide_in "$FWL_REPO" "$(j_bash 'git --no-pager push --force-with-lease origin feat/x')")"

assert "uniq in out falls through"            PASS  "$(decide "$(j_bash 'uniq in out')")"
assert "uniq -c in out falls through"         PASS  "$(decide "$(j_bash 'uniq -c in out')")"
assert "uniq -f 1 in out falls through"       PASS  "$(decide "$(j_bash 'uniq -f 1 in out')")"
assert "uniq --skip-fields 1 in out falls through" PASS "$(decide "$(j_bash 'uniq --skip-fields 1 in out')")"
assert "uniq -- in out falls through"         PASS  "$(decide "$(j_bash 'uniq -- in out')")"
assert "uniq f + glob falls through"          PASS  "$(decide "$(j_bash 'uniq in o*')")"
assert "uniq quoted >out operand falls through" PASS "$(decide "$(j_bash "uniq in '>out'")")"
assert "uniq mid-quoted 1'>'out operand falls through" PASS "$(decide "$(j_bash "uniq in 1'>'out")")"
assert "uniq escaped \\>out operand falls through" PASS "$(decide "$(j_bash 'uniq in \>out')")"
assert "uniq f ALLOW"                     ALLOW "$(decide "$(j_bash 'uniq f')")"
assert "uniq -c f ALLOW"                      ALLOW "$(decide "$(j_bash 'uniq -c f')")"
assert "uniq -f 1 f ALLOW"                    ALLOW "$(decide "$(j_bash 'uniq -f 1 f')")"
assert "uniq -f1 f ALLOW"                     ALLOW "$(decide "$(j_bash 'uniq -f1 f')")"
assert "uniq --skip-fields=1 f ALLOW"         ALLOW "$(decide "$(j_bash 'uniq --skip-fields=1 f')")"
assert "uniq f 2>/dev/null ALLOW"             ALLOW "$(decide "$(j_bash 'uniq f 2>/dev/null')")"
assert "uniq in 9x<in2 (digit-led name) falls through" PASS "$(decide "$(j_bash 'uniq in 9x<in2')")"
assert "uniq in 1a>/dev/null falls through"  PASS "$(decide "$(j_bash 'uniq in 1a>/dev/null')")"
assert "uniq 9x<in2 (one input operand) ALLOW" ALLOW "$(decide "$(j_bash 'uniq 9x<in2')")"
assert "xxd in 9x<in2 falls through"         PASS "$(decide "$(j_bash 'xxd in 9x<in2')")"
assert "uniq in 2>&1 ALLOW"                  ALLOW "$(decide "$(j_bash 'uniq in 2>&1')")"
assert "sort | uniq -c ALLOW"                 ALLOW "$(decide "$(j_bash 'sort f | uniq -c')")"
assert "rg --pre=sh falls through"            PASS  "$(decide "$(j_bash 'rg --pre=sh pat dir')")"
assert "rg --pre sh falls through"            PASS  "$(decide "$(j_bash 'rg --pre sh pat dir')")"
assert "rg --pre-glob falls through"          PASS  "$(decide "$(j_bash 'rg --pre-glob=x pat dir')")"
assert "rg --pr abbrev falls through"         PASS  "$(decide "$(j_bash 'rg --pr=sh pat dir')")"
assert "rg --hostname-bin falls through"      PASS  "$(decide "$(j_bash 'rg --hostname-bin=sh pat')")"
assert "rg --h abbrev falls through"          PASS  "$(decide "$(j_bash 'rg --h=sh pat')")"
assert "rg -z falls through"                  PASS  "$(decide "$(j_bash 'rg -z pat dir')")"
assert "rg -nz cluster falls through"         PASS  "$(decide "$(j_bash 'rg -nz pat dir')")"
assert "rg --search-zip falls through"        PASS  "$(decide "$(j_bash 'rg --search-zip pat dir')")"
assert "ripgrep --pre falls through"          PASS  "$(decide "$(j_bash 'ripgrep --pre=sh pat dir')")"
assert "ag --pager falls through"             PASS  "$(decide "$(j_bash 'ag --pager=sh pat')")"
assert "rg --pre glob falls through"          PASS  "$(decide "$(j_bash 'rg --pr* pat')")"
assert "rg pattern ALLOW"                     ALLOW "$(decide "$(j_bash 'rg pattern')")"
assert "rg -n pat dir ALLOW"                  ALLOW "$(decide "$(j_bash 'rg -n pat dir')")"
assert "rg -i --hidden pat ALLOW"             ALLOW "$(decide "$(j_bash 'rg -i --hidden pat')")"
assert "rg -ezebra file ALLOW"                ALLOW "$(decide "$(j_bash 'rg -ezebra file')")"
assert "rg -nezebra file ALLOW"               ALLOW "$(decide "$(j_bash 'rg -nezebra file')")"
assert "rg -zn pat falls through"             PASS  "$(decide "$(j_bash 'rg -zn pat dir')")"
assert "rg -nz pat falls through"             PASS  "$(decide "$(j_bash 'rg -nz pat dir')")"
assert "rg -ie pat -z falls through"          PASS  "$(decide "$(j_bash 'rg -ie pat -z dir')")"
assert "ag -Gzebra pat ALLOW"                 ALLOW "$(decide "$(j_bash 'ag -Gzebra pat')")"
assert "ag -nz pat falls through"             PASS  "$(decide "$(j_bash 'ag -nz pat')")"
assert "grep -r x . ALLOW"                    ALLOW "$(decide "$(j_bash 'grep -r x .')")"
assert "ag pat ALLOW"                         ALLOW "$(decide "$(j_bash 'ag pat')")"

LS=$'\xe2\x80\xa8'
assert "bare U+2028 never ALLOW"              PASS  "$(decide "$(j_bash "$LS")")"
assert "ls with U+2028 argument never ALLOW"  PASS  "$(decide "$(j_bash "ls${LS}-l")")"
assert "plain ls -l still ALLOW"              ALLOW "$(decide "$(j_bash 'ls -l')")"

FF=$'\f'
VT=$'\v'
assert "find / U+2028 DENY"                   DENY  "$(decide "$(j_bash "find / -name x${LS}")")"
assert "find / FF DENY"                       DENY  "$(decide "$(j_bash "find / -name x${FF}")")"
assert "find / VT DENY"                       DENY  "$(decide "$(j_bash "find / -name x${VT}")")"
assert "find / U+2028 bypass still PASS"      PASS  "$(FIND_ROOTWALK_OK=1 decide "$(j_bash "find / -name x${LS}")")"
assert "find / maxdepth U+2028 PASS"          PASS  "$(decide "$(j_bash "find / -maxdepth 2 -name x${LS}")")"
TB=$'\t'
assert "FF before find / is one word PASS"     PASS  "$(decide "$(j_bash "${FF}find / -name x")")"
assert "find FF / is one word PASS"            PASS  "$(decide "$(j_bash "find${FF}/ -name x")")"
assert "VT before find / is one word PASS"     PASS  "$(decide "$(j_bash "${VT}find / -name x")")"
assert "find VT / is one word PASS"            PASS  "$(decide "$(j_bash "find${VT}/ -name x")")"
assert "U+2028 before find / is one word PASS" PASS  "$(decide "$(j_bash "${LS}find / -name x")")"
assert "find U+2028 / is one word PASS"        PASS  "$(decide "$(j_bash "find${LS}/ -name x")")"
assert "for-loop FF find / is one word PASS"   PASS  "$(decide "$(j_bash "for f in a; do ${FF}find / -name x; done")")"
assert "tab-separated find / still DENY"       DENY  "$(decide "$(j_bash "find${TB}/ -name x")")"
PS=$'\xe2\x80\xa9'
EN=$'\xe2\x80\x82'
ID=$'\xe3\x80\x80'
assert "U+2029 before find / never ALLOW"      PASS  "$(decide "$(j_bash "${PS}find / -name x")")"
assert "U+2002 before find / never ALLOW"      PASS  "$(decide "$(j_bash "${EN}find / -name x")")"
assert "U+3000 before find / never ALLOW"      PASS  "$(decide "$(j_bash "${ID}find / -name x")")"
assert "true; U+2029 find / never ALLOW"       PASS  "$(decide "$(j_bash "true; ${PS}find / -name x")")"
assert "impacted-suites literal FF never ALLOW" PASS "$(decide "$(j_bash "bash scripts/cr/impacted-suites.sh${FF}")")"

CR=$'\r'
assert "find / CR-maxdepth DENY"               DENY  "$(decide "$(j_bash "find / ${CR}-maxdepth 1")")"
assert "find / CR-maxdepth after -name DENY"   DENY  "$(decide "$(j_bash "find / -name x ${CR}-maxdepth 1")")"
assert "ctl: find / -maxdepth 1 stays ALLOW"   ALLOW "$(decide "$(j_bash "find / -maxdepth 1")")"
assert "ctl: find . CR-maxdepth stays ALLOW"   ALLOW "$(decide "$(j_bash "find . -name x ${CR}-maxdepth 1")")"
assert "du / never ALLOW"                      PASS  "$(decide "$(j_bash "du /")")"
assert "du -sh / never ALLOW"                  PASS  "$(decide "$(j_bash "du -sh /")")"
assert "ls -R / never ALLOW"                   PASS  "$(decide "$(j_bash "ls -R /")")"
assert "ls -laR / never ALLOW"                 PASS  "$(decide "$(j_bash "ls -laR /")")"
assert "ls --recursive / never ALLOW"          PASS  "$(decide "$(j_bash "ls --recursive /")")"
assert "grep -r x / never ALLOW"               PASS  "$(decide "$(j_bash "grep -r x /")")"
assert "grep -rn x / never ALLOW"              PASS  "$(decide "$(j_bash "grep -rn x /")")"
assert "grep -e x -R / never ALLOW"            PASS  "$(decide "$(j_bash "grep -e x -R /")")"
assert "grep -d recurse x / never ALLOW"       PASS  "$(decide "$(j_bash "grep -d recurse x /")")"
assert "rg x / never ALLOW"                    PASS  "$(decide "$(j_bash "rg x /")")"
assert "tree / never ALLOW"                    PASS  "$(decide "$(j_bash "tree /")")"
assert "du /. never ALLOW"                     PASS  "$(decide "$(j_bash "du /.")")"
assert "ls -R /tmp/.. never ALLOW"             PASS  "$(decide "$(j_bash "ls -R /tmp/..")")"
assert "ctl: du -sh . stays ALLOW"             ALLOW "$(decide "$(j_bash "du -sh .")")"
assert "ctl: du -sh ~ stays ALLOW"             ALLOW "$(decide "$(j_bash "du -sh ~")")"
assert "ctl: ls / stays ALLOW"                 ALLOW "$(decide "$(j_bash "ls /")")"
assert "ctl: ls -R src stays ALLOW"            ALLOW "$(decide "$(j_bash "ls -R src")")"
assert "ctl: grep -rn / src stays ALLOW"       ALLOW "$(decide "$(j_bash "grep -rn / src")")"
assert "ctl: grep x / (no -r) stays ALLOW"     ALLOW "$(decide "$(j_bash "grep x /")")"
assert "ctl: rg x src stays ALLOW"             ALLOW "$(decide "$(j_bash "rg x src")")"
assert "tree -L 1 / (old ctl) never ALLOW"      PASS  "$(decide "$(j_bash "tree -L 1 /")")"
assert "ctl: tree src stays ALLOW"             ALLOW "$(decide "$(j_bash "tree src")")"
assert "rg -efoo / never ALLOW"                PASS  "$(decide "$(j_bash "rg -efoo /")")"
assert "ag -efoo / never ALLOW"                PASS  "$(decide "$(j_bash "ag -efoo /")")"
assert "rg -e foo / never ALLOW"               PASS  "$(decide "$(j_bash "rg -e foo /")")"
assert "grep -r -- x / never ALLOW"            PASS  "$(decide "$(j_bash "grep -r -- x /")")"
assert "ls -- -R / (-R is a filename) ALLOW"   ALLOW "$(decide "$(j_bash "ls -- -R /")")"
assert "ctl: rg -efoo src stays ALLOW"         ALLOW "$(decide "$(j_bash "rg -efoo src")")"
assert "rg --files / never ALLOW"              PASS  "$(decide "$(j_bash "rg --files /")")"
assert "rg --files -g x / never ALLOW"         PASS  "$(decide "$(j_bash "rg --files -g x /")")"
assert "rg -gfoo / src (pattern /) ALLOW"      ALLOW "$(decide "$(j_bash "rg -gfoo / src")")"
assert "grep recurse / (no -r) ALLOW"          ALLOW "$(decide "$(j_bash "grep recurse /")")"
assert "grep -d recurse x / never ALLOW"       PASS  "$(decide "$(j_bash "grep -d recurse x /")")"
assert "rg -nefoo / never ALLOW"               PASS  "$(decide "$(j_bash "rg -nefoo /")")"
assert "tree -I -L / never ALLOW"              PASS  "$(decide "$(j_bash "tree -I -L /")")"
assert "tree -P -L / never ALLOW"              PASS  "$(decide "$(j_bash "tree -P -L /")")"
assert "tree -I x -L 1 / never ALLOW"           PASS  "$(decide "$(j_bash "tree -I x -L 1 /")")"
assert "rg -e / src (pattern /) ALLOW"         ALLOW "$(decide "$(j_bash "rg -e / src")")"
assert "rg -ne / src (pattern /) ALLOW"        ALLOW "$(decide "$(j_bash "rg -ne / src")")"
assert "grep -r -e / src (pattern /) ALLOW"    ALLOW "$(decide "$(j_bash "grep -r -e / src")")"
assert "grep -rne / src (pattern /) ALLOW"     ALLOW "$(decide "$(j_bash "grep -rne / src")")"
assert "grep -r -e x / never ALLOW"            PASS  "$(decide "$(j_bash "grep -r -e x /")")"
assert "grep -ref / never ALLOW"               PASS  "$(decide "$(j_bash "grep -ref /")")"
assert "tree -aI -L / never ALLOW"             PASS  "$(decide "$(j_bash "tree -aI -L /")")"
assert "tree -aP -L / never ALLOW"             PASS  "$(decide "$(j_bash "tree -aP -L /")")"
assert "tree -aL 1 / never ALLOW"              PASS  "$(decide "$(j_bash "tree -aL 1 /")")"
assert "tree -aI x -L 1 / never ALLOW"          PASS  "$(decide "$(j_bash "tree -aI x -L 1 /")")"
assert "ctl: grep -rne x src stays ALLOW"      ALLOW "$(decide "$(j_bash "grep -rne x src")")"
assert "grep -id recurse x / never ALLOW"      PASS  "$(decide "$(j_bash "grep -id recurse x /")")"
assert "grep -drecurse x / never ALLOW"        PASS  "$(decide "$(j_bash "grep -drecurse x /")")"
assert "grep --recur x / never ALLOW"          PASS  "$(decide "$(j_bash "grep --recur x /")")"
assert "grep --rec x / never ALLOW"            PASS  "$(decide "$(j_bash "grep --rec x /")")"
assert "grep --dir=recurse x / never ALLOW"    PASS  "$(decide "$(j_bash "grep --dir=recurse x /")")"
assert "grep --deref x / never ALLOW"          PASS  "$(decide "$(j_bash "grep --deref x /")")"
assert "ls --recur / never ALLOW"              PASS  "$(decide "$(j_bash "ls --recur /")")"
assert "grep -r --regex=x / never ALLOW"       PASS  "$(decide "$(j_bash "grep -r --regex=x /")")"
assert "rg -pex / never ALLOW"                 PASS  "$(decide "$(j_bash "rg -pex /")")"
assert "tree -T -L / never ALLOW"              PASS  "$(decide "$(j_bash "tree -T -L /")")"
assert "tree -H -L / never ALLOW"              PASS  "$(decide "$(j_bash "tree -H -L /")")"
assert "ag -gx / never ALLOW"                  PASS  "$(decide "$(j_bash "ag -gx /")")"
assert "du -sh /* never ALLOW"                 PASS  "$(decide "$(j_bash "du -sh /*")")"
assert "ls -R /* never ALLOW"                  PASS  "$(decide "$(j_bash "ls -R /*")")"
assert "grep -r x /* never ALLOW"              PASS  "$(decide "$(j_bash "grep -r x /*")")"
assert "du -sh ~/../.. never ALLOW"            PASS  "$(decide "$(j_bash "du -sh ~/../..")")"
assert "tree / CR -L 1 never ALLOW"            PASS  "$(decide "$(j_bash $'tree /\r-L 1')")"
assert "ctl: grep -rn -A3 x src stays ALLOW"   ALLOW "$(decide "$(j_bash "grep -rn -A3 x src")")"
assert "ctl: grep -r -d skip x src stays ALLOW" ALLOW "$(decide "$(j_bash "grep -r -d skip x src")")"
assert "ctl: ls -la / stays ALLOW"             ALLOW "$(decide "$(j_bash "ls -la /")")"
assert "ctl: du -sh ~/src stays ALLOW"         ALLOW "$(decide "$(j_bash "du -sh ~/src")")"
assert 'grep -r x $PWD/../.. never ALLOW'      PASS  "$(decide "$(j_bash 'grep -r x $PWD/../../../../..')")"
assert 'ls -R $OLDPWD never ALLOW'             PASS  "$(decide "$(j_bash 'ls -R $OLDPWD')")"
assert 'du -sh $X never ALLOW'                 PASS  "$(decide "$(j_bash 'du -sh $X')")"
assert 'grep $FLAG x / never ALLOW'            PASS  "$(decide "$(j_bash 'grep $FLAG x /')")"
assert 'ls $FLAG / never ALLOW'                PASS  "$(decide "$(j_bash 'ls $FLAG /')")"
assert 'ctl: du -sh $HOME as before'           PASS  "$(decide "$(j_bash 'du -sh $HOME')")"
assert 'ctl: du -sh ${HOME} as before'         PASS  "$(decide "$(j_bash 'du -sh ${HOME}')")"
assert "tree -L 99999 / never ALLOW"           PASS  "$(decide "$(j_bash "tree -L 99999 /")")"
assert "tree -L99999 / never ALLOW"            PASS  "$(decide "$(j_bash "tree -L99999 /")")"
assert "tree -L 1 / never ALLOW"               PASS  "$(decide "$(j_bash "tree -L 1 /")")"
assert "ctl: tree -L 2 scripts stays ALLOW"    ALLOW "$(decide "$(j_bash "tree -L 2 scripts")")"
assert "ag -D x / never ALLOW"                 PASS  "$(decide "$(j_bash "ag -D x /")")"
assert "ag --context x / never ALLOW"          PASS  "$(decide "$(j_bash "ag --context x /")")"
assert "ag -A x / never ALLOW"                 PASS  "$(decide "$(j_bash "ag -A x /")")"
assert "ag --after x / never ALLOW"            PASS  "$(decide "$(j_bash "ag --after x /")")"
assert "ag --before x / never ALLOW"           PASS  "$(decide "$(j_bash "ag --before x /")")"
assert "ctl: rg --context 2 x scripts ALLOW"   ALLOW "$(decide "$(j_bash "rg --context 2 x scripts")")"
assert "ctl: ag x src stays ALLOW"             ALLOW "$(decide "$(j_bash "ag x src")")"
assert "grep -r '' / never ALLOW"              PASS  "$(decide "$(j_bash "grep -r '' /")")"
assert "rg '' / never ALLOW"                   PASS  "$(decide "$(j_bash "rg '' /")")"
assert "ag '' / never ALLOW"                   PASS  "$(decide "$(j_bash "ag '' /")")"
assert 'grep -r "" / never ALLOW'              PASS  "$(decide "$(j_bash 'grep -r "" /')")"
assert "ctl: grep -r '' src stays ALLOW"       ALLOW "$(decide "$(j_bash "grep -r '' src")")"
assert "grep -r 'CR' / never ALLOW"             PASS  "$(decide "$(j_bash "grep -r '"$'\r'"' /")")"
assert 'rg "CR" / never ALLOW'                  PASS  "$(decide "$(j_bash 'rg "'$'\r''" /')")"
assert "grep -r CR / (unquoted lone CR) never ALLOW" PASS "$(decide "$(j_bash "grep -r "$'\r'" /")")"
assert "ctl: grep -r 'CR' src stays ALLOW"     ALLOW "$(decide "$(j_bash "grep -r '"$'\r'"' src")")"

assert "find -files0-from never ALLOW"         PASS  "$(decide "$(j_bash "find -files0-from list")")"
assert "find . -files0-from never ALLOW"       PASS  "$(decide "$(j_bash "find . -files0-from list")")"
assert "du --files0-from=f never ALLOW"        PASS  "$(decide "$(j_bash "du -sh --files0-from=list")")"
assert "du --files0-from f never ALLOW"        PASS  "$(decide "$(j_bash "du -sh --files0-from list")")"
assert "du --files0-from=- never ALLOW"        PASS  "$(decide "$(j_bash "du --files0-from=-")")"
assert "cd / && du -sh never ALLOW"            PASS  "$(decide "$(j_bash "cd / && du -sh")")"
assert "cd / && du -sh . never ALLOW"          PASS  "$(decide "$(j_bash "cd / && du -sh .")")"
assert "cd / && grep -r x never ALLOW"         PASS  "$(decide "$(j_bash "cd / && grep -r x")")"
assert "cd / && grep -r x . never ALLOW"       PASS  "$(decide "$(j_bash "cd / && grep -r x .")")"
assert "cd / && find . never ALLOW"            PASS  "$(decide "$(j_bash "cd / && find .")")"
assert "cd / && ls -R never ALLOW"             PASS  "$(decide "$(j_bash "cd / && ls -R")")"
assert "cd // ; du -sh never ALLOW"            PASS  "$(decide "$(j_bash "cd // ; du -sh")")"
assert 'cd $X && du -sh never ALLOW'           PASS  "$(decide "$(j_bash 'cd $X && du -sh')")"
assert "cd .. && du -sh never ALLOW"           PASS  "$(decide "$(j_bash "cd .. && du -sh")")"
assert "cd /home && cd .. && du never ALLOW"   PASS  "$(decide "$(j_bash "cd /home && cd .. && du -sh")")"
assert "du 3-up chain from repo never ALLOW"   PASS  "$(decide "$(j_bash_cwd /home/u/repo "du -sh ../../..")")"
assert "du 5-up chain from repo never ALLOW"   PASS  "$(decide "$(j_bash_cwd /a/b/c/d "du -sh ../../../../..")")"
assert "ctl: cd src && du -sh stays ALLOW"     ALLOW "$(decide "$(j_bash "cd src && du -sh")")"
assert "ctl: cd /home/u/repo && grep -r ALLOW" ALLOW "$(decide "$(j_bash "cd /home/u/repo && grep -r x .")")"
assert "ctl: cd ~ && du -sh stays ALLOW"       ALLOW "$(decide "$(j_bash "cd ~ && du -sh")")"
assert "ctl: cd / && ls stays ALLOW"           ALLOW "$(decide "$(j_bash "cd / && ls")")"
assert "ctl: cd / && cat f stays ALLOW"        ALLOW "$(decide "$(j_bash "cd / && cat f")")"
assert "cd / && cd src && du -sh never ALLOW"  PASS  "$(decide "$(j_bash "cd / && cd src && du -sh")")"
assert "cd / ; cd nope ; du -sh never ALLOW"   PASS  "$(decide "$(j_bash "cd / ; cd nonexistent ; du -sh")")"
assert "cd / && cd ././ && du -sh never ALLOW" PASS  "$(decide "$(j_bash "cd / && cd ././ && du -sh")")"
assert "cd / && cd /home && du -sh never ALLOW" PASS "$(decide "$(j_bash "cd / && cd /home && du -sh")")"
SW_LINK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/sw-rootlink.XXXXXX")" || exit 1
ln -s / "$SW_LINK_DIR/rootlink"
assert "cd symlink-to-root && du -sh never ALLOW" PASS "$(decide "$(j_bash "cd $SW_LINK_DIR/rootlink && du -sh")")"
assert "cd symlink-to-root && find . never ALLOW" PASS "$(decide "$(j_bash "cd $SW_LINK_DIR/rootlink && find .")")"
mkdir "$SW_LINK_DIR/sub" && ln -s / "$SW_LINK_DIR/sub/rootlink"
assert "payload cwd symlink-to-root : du -sh never ALLOW" PASS "$(decide "$(j_bash_cwd "$SW_LINK_DIR/sub/rootlink" "du -sh")")"
assert "CDPATH hit on / : cd rootlink && du -sh never ALLOW" PASS "$(CDPATH="$SW_LINK_DIR/sub" decide "$(j_bash "cd rootlink && du -sh")")"
assert "cd sub && cd rootlink && du -sh never ALLOW" PASS "$(decide "$(j_bash "cd $SW_LINK_DIR/sub && cd rootlink && du -sh")")"
mkdir "$SW_LINK_DIR/sub2"
assert "true || cd sub2; cd rootlink; du never ALLOW" PASS "$(decide "$(j_bash_cwd "$SW_LINK_DIR" "true || cd sub2; cd rootlink; du -sh")")"
assert "cd sub2 | cat; cd rootlink; du never ALLOW"  PASS "$(decide "$(j_bash_cwd "$SW_LINK_DIR" "cd sub2 | cat; cd rootlink; du -sh")")"
assert "cd sub2 & cd rootlink; du never ALLOW"       PASS "$(decide "$(j_bash_cwd "$SW_LINK_DIR" "cd sub2 & cd rootlink; du -sh")")"
assert "quoted ~ is a dir name: cd '~' && du never ALLOW" PASS "$(decide "$(j_bash "cd '~' && du -sh")")"
assert "ctl: cd src && cd lib && du -sh stays ALLOW" ALLOW "$(decide "$(j_bash "cd src && cd lib && du -sh")")"
assert "true && cd src ; du -sh never ALLOW (cd not leading)" PASS "$(decide "$(j_bash "true && cd src ; du -sh")")"
ln -s / "$SW_LINK_DIR/~"
assert "false && cd sub2 ; cd rootlink ; du never ALLOW"   PASS "$(decide "$(j_bash_cwd "$SW_LINK_DIR" "false && cd sub2 ; cd rootlink ; du -sh")")"
assert "cd nope && cd sub2 ; cd rootlink ; du never ALLOW" PASS "$(decide "$(j_bash_cwd "$SW_LINK_DIR" "cd nope && cd sub2 ; cd rootlink ; du -sh")")"
assert "pushd sub2 ; pushd +1 ; cd rootlink ; du never ALLOW" PASS "$(decide "$(j_bash_cwd "$SW_LINK_DIR" "pushd sub2 ; pushd +1 ; cd rootlink ; du -sh")")"
assert "pushd sub2 && cd rootlink && du never ALLOW"       PASS "$(decide "$(j_bash_cwd "$SW_LINK_DIR" "pushd sub2 && cd rootlink && du -sh")")"
assert 'cd ~"" (a dir named ~ -> /) && du never ALLOW'     PASS "$(decide "$(j_bash_cwd "$SW_LINK_DIR" 'cd ~"" && du -sh')")"
assert 'cd ~"/x" && du never ALLOW'                        PASS "$(decide "$(j_bash_cwd "$SW_LINK_DIR" 'cd ~"/x" && du -sh')")"
assert "cd -P rootlink && du never ALLOW"                  PASS "$(decide "$(j_bash_cwd "$SW_LINK_DIR" "cd -P rootlink && du -sh")")"
assert "cd rootlink && du never ALLOW (leading chain)"     PASS "$(decide "$(j_bash_cwd "$SW_LINK_DIR" "cd rootlink && du -sh")")"
assert "ctl: cd sub2 && du -sh (real dir) stays ALLOW"     ALLOW "$(decide "$(j_bash_cwd "$SW_LINK_DIR" "cd sub2 && du -sh")")"
rm -rf "$SW_LINK_DIR"
assert "cd / && find -L '~' never ALLOW (quoted ~ is a name)" PASS "$(decide "$(j_bash "cd / && find -L '~' -name x")")"
assert "cd / && find -L \"~\" never ALLOW"     PASS  "$(decide "$(j_bash 'cd / && find -L "~" -name x')")"
assert "cd / && du -sh '~' never ALLOW"        PASS  "$(decide "$(j_bash "cd / && du -sh '~'")")"
assert "du -sh '~/x' never ALLOW"              PASS  "$(decide "$(j_bash "du -sh '~/x'")")"
assert "ctl: cd /home/u && find src -name x ALLOW" ALLOW "$(decide "$(j_bash 'cd /home/u && find src -name x')")"
assert "ctl: du -sh ~/src stays ALLOW (unquoted)" ALLOW "$(decide "$(j_bash 'du -sh ~/src')")"
assert "find /var/run/.. never ALLOW"          PASS  "$(decide "$(j_bash "find /var/run/.. -name x")")"
assert "ctl: find /tmp/..hidden stays ALLOW"   ALLOW "$(decide "$(j_bash "find /tmp/..hidden -name x")")"
assert "find -files0'-from' never ALLOW"       PASS  "$(decide "$(j_bash "find -files0'-from' list -name x")")"
assert "find -files0\\-from via printf never ALLOW" PASS "$(decide "$(j_bash "printf '/\\0' | find -files0\\-from - -name x")")"
assert "find -files0-fr'om' never ALLOW"       PASS  "$(decide "$(j_bash "find -files0-fr'om' list -name x")")"
assert "du --files0-fr'om'=l never ALLOW"      PASS  "$(decide "$(j_bash "du -sh --files0-fr'om'=l")")"
assert "wc --files0-from=- never ALLOW"        PASS  "$(decide "$(j_bash "wc --files0-from=-")")"
assert "find ../../../../.. never ALLOW"       PASS  "$(decide "$(j_bash "find ../../../../.. -name x")")"
assert "find .. from /home never ALLOW"        PASS  "$(decide "$(j_bash_cwd /home "find .. -name x")")"
assert 'find ~/../.. never ALLOW'              PASS  "$(decide "$(j_bash 'find ~/../.. -name x')")"
assert "ctl: find . -name x stays ALLOW"       ALLOW "$(decide "$(j_bash "find . -name x")")"
assert "ctl: find src -name x stays ALLOW"     ALLOW "$(decide "$(j_bash "find src -name x")")"
assert "cd ~/../.. && du -sh never ALLOW"      PASS  "$(decide "$(j_bash 'cd ~/../.. && du -sh')")"
assert "xxd in trailing-CR never ALLOW"        PASS  "$(decide "$(j_bash "xxd in ${CR}")")"
assert "uniq a trailing-CR never ALLOW"        PASS  "$(decide "$(j_bash "uniq a ${CR}")")"
sw_in_root=$(cd / && printf '%s' "$(j_bash "du -sh")" | bash "$HOOK" 2>/dev/null); sw_in_root_rc=$?
sw_in_root_ctl=$(cd / && printf '%s' "$(j_bash "ls README.md")" | bash "$HOOK" 2>/dev/null)
if [ "$sw_in_root_rc" != 0 ]; then
    echo "FAIL no payload cwd, hook run from / : the hook invocation failed (rc=$sw_in_root_rc)"; FAILED=$((FAILED + 1))
elif ! grepq "$sw_in_root_ctl" '"permissionDecision":"allow"'; then
    echo "FAIL no payload cwd, hook run from / : the probe control (ls README.md) did not ALLOW, so the probe is vacuous"; FAILED=$((FAILED + 1))
elif [ -n "$sw_in_root" ]; then
    echo "FAIL no payload cwd, hook run from / : du -sh must PASS (no decision), got: $sw_in_root"; FAILED=$((FAILED + 1))
else
    echo "PASS no payload cwd, hook run from / : du -sh never ALLOW (PASS)"
fi
assert "payload cwd / : du -sh never ALLOW"    PASS  "$(decide "$(j_bash_cwd / "du -sh")")"
assert "payload cwd / : grep -r x . never ALLOW" PASS "$(decide "$(j_bash_cwd / "grep -r x .")")"
assert "ctl: payload cwd repo : du -sh ALLOW"  ALLOW "$(decide "$(j_bash_cwd /home/u/repo "du -sh")")"
assert "cd src CR && grep -r never ALLOW"          PASS  "$(decide "$(j_bash "cd src${CR} && grep -r x .")")"
assert "cd src CR && du -sh never ALLOW"           PASS  "$(decide "$(j_bash "cd src${CR} && du -sh")")"
assert "cd src TAB && grep -r never ALLOW"         PASS  "$(decide "$(j_bash "cd src$(printf '\t') && grep -r x .")")"
assert "cd non-ASCII && grep -r never ALLOW"       PASS  "$(decide "$(j_bash "cd sr$(printf '\303\251') && grep -r x .")")"
decide_utf8() {
    local out rc
    out=$(printf '%s' "$1" | LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 bash "$HOOK" 2>/dev/null); rc=$?
    if [ "$rc" != 0 ]; then echo "RC$rc"; elif grepq "$out" '"permissionDecision":"allow"'; then echo "ALLOW"; else echo "PASS"; fi
}
decide_utf8_lang_only() {
    local out rc
    out=$(printf '%s' "$1" | env -u LC_ALL -u LC_COLLATE LANG=en_US.UTF-8 bash "$HOOK" 2>/dev/null); rc=$?
    if [ "$rc" != 0 ]; then echo "RC$rc"; elif grepq "$out" '"permissionDecision":"allow"'; then echo "ALLOW"; else echo "PASS"; fi
}
assert "ctl: cd src && grep -r x . ALLOW (LC_ALL=en_US.UTF-8)" ALLOW "$(decide_utf8 "$(j_bash "cd src && grep -r x .")")"
assert "ctl: cd src && grep -r x . ALLOW (LANG=en_US.UTF-8 only)" ALLOW "$(decide_utf8_lang_only "$(j_bash "cd src && grep -r x .")")"
assert "cd non-ASCII && grep -r never ALLOW (LC_ALL=en_US.UTF-8)" PASS "$(decide_utf8 "$(j_bash "cd sr$(printf '\303\251') && grep -r x .")")"
assert "cd non-ASCII && grep -r never ALLOW (LANG=en_US.UTF-8 only)" PASS "$(decide_utf8_lang_only "$(j_bash "cd sr$(printf '\303\251') && grep -r x .")")"
assert "cd 'src' quoted && grep -r never ALLOW"    PASS  "$(decide "$(j_bash "cd 'src' && grep -r x .")")"
assert "cd src && grep -r x . ALLOW"               ALLOW "$(decide "$(j_bash "cd src && grep -r x .")")"
assert "cd /home/u/repo && du -sh ALLOW"           ALLOW "$(decide "$(j_bash "cd /home/u/repo && du -sh")")"
assert "cd .. && du -sh never ALLOW"               PASS  "$(decide "$(j_bash "cd .. && du -sh")")"
assert "cd src/../.. && grep -r never ALLOW"       PASS  "$(decide "$(j_bash "cd src/../.. && grep -r x .")")"
assert "cd ~nobody && du -sh never ALLOW"          PASS  "$(decide "$(j_bash "cd ~nobody && du -sh")")"
assert "cd ~- && du -sh never ALLOW"               PASS  "$(decide "$(j_bash "cd ~- && du -sh")")"
assert "cd ~+ && du -sh never ALLOW"               PASS  "$(decide "$(j_bash "cd ~+ && du -sh")")"
assert "xxd in CR-u never ALLOW"               PASS  "$(decide "$(j_bash "xxd in ${CR}-u")")"
assert "xxd in CR-out never ALLOW"             PASS  "$(decide "$(j_bash "xxd in ${CR}out")")"
assert "uniq a CR-f never ALLOW"               PASS  "$(decide "$(j_bash "uniq a ${CR}-f")")"
assert "uniq a CR-out never ALLOW"             PASS  "$(decide "$(j_bash "uniq a ${CR}out")")"
assert "ctl: xxd in stays ALLOW"               ALLOW "$(decide "$(j_bash "xxd in")")"
assert "ctl: uniq -c a stays ALLOW"            ALLOW "$(decide "$(j_bash "uniq -c a")")"

echo ""
if [ "$FAILED" -eq 0 ]; then
    echo "All cases passed."
    exit 0
else
    echo "$FAILED case(s) failed."
    exit 1
fi
