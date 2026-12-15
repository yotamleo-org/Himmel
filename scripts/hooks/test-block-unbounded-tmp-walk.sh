#!/usr/bin/env bash
# Tests for scripts/hooks/block-unbounded-tmp-walk.sh: unbounded himmel_tmp root walks are denied, bounded probes and subdirectory reads pass.
# Usage: bash scripts/hooks/test-block-unbounded-tmp-walk.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="${HOOK:-$SCRIPT_DIR/block-unbounded-tmp-walk.sh}"
BASH_ABS=$(command -v bash)
command -v jq >/dev/null 2>&1 || { echo "FATAL: the suite needs jq to build payloads" >&2; exit 1; }

pass=0
fail=0

run_hook() {
    out=$(printf '%s' "$1" | "$BASH_ABS" "$HOOK" 2>&1)
    rc=$?
}

bash_payload() { jq -nc --arg c "$1" '{hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: $c}}'; }

deny() {
    run_hook "$(bash_payload "$2")"
    if [ "$rc" = 2 ] && grep -qF "ls ~/himmel_tmp | wc -l" <<<"$out" && grep -qF "maxdepth" <<<"$out"; then
        echo "ok   deny: $1"; pass=$((pass + 1))
    else
        echo "FAIL deny: $1 (rc=$rc)"; printf '  out: %s\n' "$out"; fail=$((fail + 1))
    fi
}

allow() {
    run_hook "$(bash_payload "$2")"
    if [ "$rc" = 0 ] && [ -z "$out" ]; then
        echo "ok   allow: $1"; pass=$((pass + 1))
    else
        echo "FAIL allow: $1 (rc=$rc)"; printf '  out: %s\n' "$out"; fail=$((fail + 1))
    fi
}

deny "python os.walk of the absolute root" "python3 -c \"import os; [print(r) for r, d, f in os.walk('/home/o/himmel_tmp')]\""
deny "python os.walk through expanduser" "python3 -c \"import os; os.walk(os.path.expanduser('~/himmel_tmp'))\""
deny "python Path.rglob over the root" "python3 -c \"from pathlib import Path; list(Path.home().joinpath('himmel_tmp').rglob('*.log'))\""
deny "python rglob through a Path('~/himmel_tmp/')" "python -c \"import pathlib; pathlib.Path('/home/x/himmel_tmp/').rglob('*')\""
deny "python heredoc os.walk" $'python3 - <<\'EOF\'\nimport os\nfor r, d, f in os.walk("/home/o/himmel_tmp"):\n    pass\nEOF'
deny "python glob with ** and recursive" "python3 -c \"import glob; glob.glob('/home/o/himmel_tmp/**/*.py', recursive=True)\""
deny "node recursive readdirSync" "node -e \"require('fs').readdirSync('/home/o/himmel_tmp', {recursive: true})\""
deny "find on the tilde root" "find ~/himmel_tmp -name '*.log'"
deny "find on \$HOME root" "find \$HOME/himmel_tmp -type f"
deny "find on quoted \${HOME} root" "find \"\${HOME}/himmel_tmp\" -type f -size +1M"
deny "find on the absolute root with a trailing slash" "find /home/o/himmel_tmp/ -type f"
deny "find on the root glob" "find ~/himmel_tmp/* -name x"
deny "find with maxdepth 3" "find ~/himmel_tmp -maxdepth 3 -type f"
deny "find with maxdepth 10" "find ~/himmel_tmp -maxdepth 10"
deny "find behind a pipe" "find ~/himmel_tmp -type f | head"
deny "find behind sudo and env" "sudo env X=1 find ~/himmel_tmp -type f"
deny "find behind timeout" "timeout 30 find ~/himmel_tmp -type f"
deny "find in bash -c" "bash -c \"find ~/himmel_tmp -type f\""
deny "find in a subshell" "x=\$(find ~/himmel_tmp -type f | wc -l); echo \"\$x\""
deny "grep -r on the root" "grep -r TODO ~/himmel_tmp"
deny "grep -R on the root" "grep -R TODO ~/himmel_tmp"
deny "grep -rn on the root glob" "grep -rn TODO ~/himmel_tmp/*"
deny "grep --recursive" "grep --recursive TODO \$HOME/himmel_tmp"
deny "grep -rE with a pipe in the pattern" "grep -rE 'a|b' /home/o/himmel_tmp"
deny "rgrep on the root" "rgrep TODO ~/himmel_tmp"
deny "rg on the root" "rg TODO ~/himmel_tmp"
deny "rg --files on the root" "rg --files ~/himmel_tmp"
deny "rg with a deep bound" "rg --max-depth 5 TODO ~/himmel_tmp"
deny "ls -R on the root" "ls -R ~/himmel_tmp"
deny "ls -laR on the root" "ls -laR ~/himmel_tmp"
deny "fd on the root" "fd . ~/himmel_tmp"
deny "tree on the root" "tree ~/himmel_tmp"
deny "walk after a cd chain" "cd /tmp && find ~/himmel_tmp -type f"

allow "ls of the root" "ls ~/himmel_tmp"
allow "ls -la of the root" "ls -la ~/himmel_tmp"
allow "count entries" "ls ~/himmel_tmp | wc -l"
allow "du -sh of the root" "du -sh ~/himmel_tmp"
allow "du -sh of the root glob" "du -sh ~/himmel_tmp/*"
allow "du -sh sorted" "du -sh ~/himmel_tmp/* | sort -h | tail"
allow "find maxdepth 1" "find ~/himmel_tmp -maxdepth 1"
allow "find maxdepth 2" "find ~/himmel_tmp -maxdepth 2 -type d"
allow "find maxdepth after other tests" "find ~/himmel_tmp -type d -maxdepth 1"
allow "find maxdepth 0" "find ~/himmel_tmp -maxdepth 0"
allow "find maxdepth 1 behind a pipe" "find \$HOME/himmel_tmp -maxdepth 1 -type d | head"
allow "find in one ticket directory" "find ~/himmel_tmp/ticket-a -type f"
allow "find in a nested ticket directory" "find /home/o/himmel_tmp/ticket-a/sub -name '*.log'"
allow "grep -r in one ticket directory" "grep -rn TODO ~/himmel_tmp/ticket-a/"
allow "rg in one ticket directory" "rg TODO ~/himmel_tmp/ticket-a"
allow "rg with depth 2" "rg -d 2 TODO ~/himmel_tmp"
allow "grep without -r over the root glob" "grep TODO ~/himmel_tmp/*"
allow "cat a file in a ticket directory" "cat ~/himmel_tmp/ticket-a/notes.txt"
allow "python walk of one ticket directory" "python3 -c \"import os; list(os.walk('/home/o/himmel_tmp/ticket-a'))\""
allow "python listdir of the root" "python3 -c \"import os; print(len(os.listdir('/home/o/himmel_tmp')))\""
allow "python first level of the root" "python3 -c \"import os; print(next(os.walk('/home/o/himmel_tmp'))[1])\""
allow "python rglob of one ticket directory" "python3 -c \"from pathlib import Path; list(Path('/home/o/himmel_tmp/ticket-c').rglob('*'))\""
allow "echo that mentions a walk" "echo 'find ~/himmel_tmp -type f'"
allow "git commit mentioning a walk" "git commit -m 'block find ~/himmel_tmp and os.walk(himmel_tmp)'"
allow "heredoc commit message mentioning a walk" $'git commit -F - <<\'EOF\'\nfind ~/himmel_tmp -type f\nos.walk(\'/home/o/himmel_tmp\')\nEOF'
allow "cat a heredoc that holds a walk" $'cat > x.sh <<\'EOF\'\nfind ~/himmel_tmp -type f\nEOF'
allow "grep excluding the root" "grep -rn TODO docs/ --exclude-dir=himmel_tmp"
allow "rg ignoring the root" "rg TODO src -g '!himmel_tmp'"
allow "unrelated command" "ls -la"
allow "mkdir under the root" "mkdir -p ~/himmel_tmp/ticket-b"
allow "rm of a ticket directory" "rm -rf ~/himmel_tmp/ticket-a"
allow "find of a lookalike name" "find ~/not_himmel_tmp -type f"

run_hook ''
if [ "$rc" = 0 ]; then echo "ok   allow: empty stdin"; pass=$((pass + 1)); else echo "FAIL allow: empty stdin (rc=$rc)"; fail=$((fail + 1)); fi
run_hook 'not json'
if [ "$rc" = 0 ]; then echo "ok   allow: malformed JSON (workflow guard fails open)"; pass=$((pass + 1)); else echo "FAIL allow: malformed JSON (rc=$rc)"; fail=$((fail + 1)); fi
run_hook "$(jq -nc '{tool_name: "Read", tool_input: {file_path: "/home/o/himmel_tmp"}}')"
if [ "$rc" = 0 ]; then echo "ok   allow: a non-Bash tool"; pass=$((pass + 1)); else echo "FAIL allow: a non-Bash tool (rc=$rc)"; fail=$((fail + 1)); fi

echo
echo "test-block-unbounded-tmp-walk: $pass passed, $fail failed"
[ "$fail" = 0 ]
