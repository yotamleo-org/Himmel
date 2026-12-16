#!/usr/bin/env bash
# Tests for scripts/hooks/block-unbounded-tmp-walk.sh: unbounded himmel_tmp root walks are denied, bounded probes and subdirectory reads pass.
# Promise: a walk of the himmel_tmp root that the guard misses would let an unbounded scan reach the tree again. Usage: bash scripts/hooks/test-block-unbounded-tmp-walk.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOOK="${HOOK:-$SCRIPT_DIR/block-unbounded-tmp-walk.sh}"
BASH_ABS=$(command -v bash)
# shellcheck source=../lib/timeout-bin.sh
. "$SCRIPT_DIR/../lib/timeout-bin.sh" 2>/dev/null
command -v jq >/dev/null 2>&1 || { echo "FATAL: the suite needs jq to build payloads" >&2; exit 1; }

pass=0
fail=0

run_hook() {
    out=$(printf '%s' "$1" | ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 5} "$BASH_ABS" "$HOOK" 2>&1)
    rc=$?
}

bash_payload() { jq -nc --arg c "$1" --arg w "${PAYLOAD_CWD:-}" '{hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: $c}} + (if $w == "" then {} else {cwd: $w} end)'; }

deny() {
    run_hook "$(bash_payload "$2")"
    if [ "$rc" = 2 ] && grep -qF "ls ~/himmel_tmp | wc -l" <<<"$out" && grep -qF "ls -la ~/himmel_tmp" <<<"$out" && grep -qF "maxdepth" <<<"$out" && ! grep -qF "du -sh" <<<"$out"; then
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
deny "walk after a cd chain" "cd /srv && find ~/himmel_tmp -type f"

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
allow "rg with --max-depth 2" "rg --max-depth 2 TODO ~/himmel_tmp"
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

allow "bash -s reading a script from a pipe terminates" "cat ~/himmel_tmp/ticket-a/check.sh | bash -s"
allow "sh -e -u options with no script terminate" "cat ~/himmel_tmp/ticket-a/check.sh | sh -eu"
deny "bash -c body is read" "bash -c 'find ~/himmel_tmp -type f'"
deny "bash -lc body is read" "bash -lc 'find ~/himmel_tmp -type f'"
deny "eval body is read" "eval 'find ~/himmel_tmp -type f'"

allow "ls -ltr (reverse sort) of the root" "ls -ltr ~/himmel_tmp"
allow "ls -r of the root" "ls -r ~/himmel_tmp"
allow "ls -lSr of the root" "ls -lSr ~/himmel_tmp"
deny "ls --recursive of the root" "ls --recursive ~/himmel_tmp"
deny "ls -lR of the root" "ls -lR ~/himmel_tmp"

allow "rg searching for the literal himmel_tmp" "rg -n 'himmel_tmp' scripts/"
allow "grep -r searching for the literal himmel_tmp" "grep -rn himmel_tmp scripts/ docs/"
allow "grep -r -e pattern himmel_tmp in a repo path" "grep -rn -e himmel_tmp scripts/"
allow "ag searching for the literal himmel_tmp" "ag himmel_tmp scripts/"
allow "rg --glob naming himmel_tmp" "rg TODO scripts/ --glob '!himmel_tmp'"
deny "rg pattern then the root" "rg TODO ~/himmel_tmp"
deny "rg -e pattern then the root" "rg -e TODO ~/himmel_tmp"
deny "grep -r -e pattern then the root" "grep -rn -e himmel_tmp ~/himmel_tmp"
deny "grep -r pattern then the bare relative root" "grep -rn TODO himmel_tmp/"

deny "rg -L is symlink following, not a depth" "rg -L TODO ~/himmel_tmp"
allow "rg --max-depth 1" "rg --max-depth 1 TODO ~/himmel_tmp"
allow "rg --max-depth=2" "rg --max-depth=2 TODO ~/himmel_tmp"
deny "fd -L is symlink following, not a depth" "fd -L . ~/himmel_tmp"
allow "fd -d 2" "fd -d 2 . ~/himmel_tmp"
allow "fd --max-depth 1" "fd --max-depth 1 . ~/himmel_tmp"
deny "fd with no bound" "fd . ~/himmel_tmp"
allow "tree -L 2" "tree -L 2 ~/himmel_tmp"
deny "tree -d with no -L" "tree -d ~/himmel_tmp"
allow "ag --depth 1" "ag --depth 1 TODO ~/himmel_tmp"
deny "ag --max-depth is not an ag option" "ag --max-depth 1 TODO ~/himmel_tmp"
deny "ack has no depth bound" "ack TODO ~/himmel_tmp"
deny "ack --depth is not an ack option" "ack --depth 1 TODO ~/himmel_tmp"
deny "find -name holding the text -maxdepth 1" "find ~/himmel_tmp -name '-maxdepth 1'"
deny "find -path holding the text -maxdepth 1" "find ~/himmel_tmp -path '*-maxdepth 1*' -type f"
deny "find -exec holding the text -maxdepth 1" "find ~/himmel_tmp -exec stat -maxdepth 1 \\;"
allow "find -name then a real -maxdepth" "find ~/himmel_tmp -name 'x*' -maxdepth 1"
allow "find -H with a real -maxdepth" "find -H ~/himmel_tmp -maxdepth 1"
deny "find -maxdepth with an unknown value" "find ~/himmel_tmp -maxdepth \$N"

deny "find of root/." "find ~/himmel_tmp/. -type f"
deny "find of root/./" "find ~/himmel_tmp/./ -type f"
deny "find of root//" "find ~/himmel_tmp// -type f"
deny "grep -r of root/." "grep -r TODO ~/himmel_tmp/."
deny "rg of root/./*" "rg TODO ~/himmel_tmp/./*"

deny "find in a double-quoted command substitution" "count=\"\$(find ~/himmel_tmp -type f | wc -l)\""
deny "find in a double-quoted backtick" "echo \"\`find ~/himmel_tmp -type f\`\""
deny "grep -r in a double-quoted substitution argument" "echo \"hits: \$(grep -r TODO ~/himmel_tmp)\""
deny "walk nested in two double-quoted substitutions" "echo \"\$(echo \"\$(find ~/himmel_tmp -type f)\")\""
allow "ls in a double-quoted command substitution" "count=\"\$(ls ~/himmel_tmp | wc -l)\""
allow "bounded find in a double-quoted substitution" "x=\"\$(find ~/himmel_tmp -maxdepth 1 -type d)\""

deny "cd to the root then find ." "cd ~/himmel_tmp && find . -type f"
deny "cd to the root then find with no path" "cd ~/himmel_tmp && find -type f"
deny "cd to the root then grep -r ." "cd ~/himmel_tmp; grep -r TODO ."
deny "cd to the root then rg" "cd ~/himmel_tmp && rg TODO"
deny "cd to the root then fd" "cd ~/himmel_tmp && fd txt"
deny "cd to the root then tree" "cd ~/himmel_tmp && tree"
deny "cd to the root then ls -R" "cd ~/himmel_tmp && ls -R"
deny "pushd to the root then find ." "pushd ~/himmel_tmp && find . -name x"
deny "cd to the root then find *" "cd ~/himmel_tmp && find * -type f"
allow "cd to a ticket directory then find ." "cd ~/himmel_tmp/ticket-a && find . -type f"
allow "cd to the root then away then find ." "cd ~/himmel_tmp && cd /srv && find . -type f"
allow "cd to the root then bounded find ." "cd ~/himmel_tmp && find . -maxdepth 1"
allow "cd to the root then ls" "cd ~/himmel_tmp && ls"
deny "cd to the root then popd with an empty stack then find ." "cd ~/himmel_tmp && popd && find . -type f"
allow "cd elsewhere then find . with the root only mentioned" "cd /srv && find . -type f -name himmel_tmp"

allow "a default expansion holding a date next to the root" "echo \"\${label:-\$(date)}\" ~/himmel_tmp"
allow "a default expansion next to a root listing" "ls \"\${dir:-\$HOME}/himmel_tmp\""
deny "a default expansion holding a walk" "echo \"\${label:-\$(find ~/himmel_tmp -type f)}\""
deny "an unquoted default expansion holding a walk" "echo \${label:-\$(find ~/himmel_tmp -type f)}"

deny "cd to the root then a double-quoted substitution walking ." "cd ~/himmel_tmp && count=\"\$(find . -type f | wc -l)\""
deny "cd to the root then a substitution inside an argument" "cd ~/himmel_tmp && echo \"n: \$(grep -r TODO .)\""
allow "cd to a ticket directory then a substitution walking ." "cd ~/himmel_tmp/ticket-a && count=\"\$(find . -type f | wc -l)\""
allow "cd elsewhere then a substitution walking ." "cd /srv && x=\"\$(find . -type f)\""
deny "a cd to the root inside a substitution then a walk" "x=\"\$(cd ~/himmel_tmp && find . -type f)\""

deny "cd root, pushd away, popd back, find ." "cd ~/himmel_tmp && pushd /srv && popd && find . -type f"
deny "cd root, two pushd and two popd, find ." "cd ~/himmel_tmp && pushd /srv && pushd ~/himmel_tmp && popd && popd && find . -type f"
deny "cd root, pushd away, bare pushd swaps back, find ." "cd ~/himmel_tmp && pushd /srv && pushd && find . -type f"
allow "cd root, pushd away, find . in the other directory" "cd ~/himmel_tmp && pushd /srv && find . -type f"
allow "cd elsewhere, pushd a ticket directory, popd, find ." "cd /srv && pushd ~/himmel_tmp/ticket-a && popd && find . -type f"
allow "pushd the root then popd back to where it started" "pushd ~/himmel_tmp && popd && find . -type f"
deny "popd with an empty stack leaves the root flag" "cd ~/himmel_tmp; popd; find . -type f"

deny "cd root then cd . stays in the root" "cd ~/himmel_tmp && cd . && find . -type f"
deny "cd root then cd ./ stays in the root" "cd ~/himmel_tmp && cd ./ && ls -R"
allow "cd root then cd .. leaves the root" "cd ~/himmel_tmp && cd .. && find . -type f"
allow "cd root then cd into a ticket directory leaves the root" "cd ~/himmel_tmp && cd ticket-a && find . -type f"

deny "a quoted ) inside a double-quoted substitution" "echo \"\$(grep -r ')' ~/himmel_tmp)\""
deny "a double-quoted ) inside a double-quoted substitution" "echo \"\$(grep -r \"x)\" ~/himmel_tmp)\""
deny "a nested double-quoted substitution then a walk" "echo \"\$(echo \"\$(echo a)\" \$(find ~/himmel_tmp -type f))\""
allow "a quoted ) in a substitution that searches a repo path" "echo \"\$(grep -rn ')' scripts/)\""

deny "grep -r --color with a bare optional argument" "grep -r --color TODO ~/himmel_tmp"
deny "grep -r --colour with a bare optional argument" "grep -r --colour TODO ~/himmel_tmp"
deny "ls -R --color with a bare optional argument" "ls -R --color ~/himmel_tmp"
deny "ls -R --classify" "ls -R --classify ~/himmel_tmp"
deny "ls -R --hyperlink" "ls -R --hyperlink ~/himmel_tmp"
allow "grep -r --color=always on a repo path" "grep -rn --color=always TODO scripts/"
allow "ls -R --color=never on a repo path" "ls -R --color=never scripts/"

deny "find -- then the root" "find -- ~/himmel_tmp -type f"
deny "find -H -- then the root" "find -H -- ~/himmel_tmp -type f"
allow "find -- then a ticket directory" "find -- ~/himmel_tmp/ticket-a -type f"
allow "find -- then the root with a bound" "find -- ~/himmel_tmp -maxdepth 1"

deny "find -exec holding a literal + before -maxdepth" "find ~/himmel_tmp -exec echo + -maxdepth 1 {} \\;"
allow "find -exec {} + then a real -maxdepth" "find ~/himmel_tmp -exec stat {} + -maxdepth 1"
allow "find -maxdepth then -exec {} +" "find ~/himmel_tmp -maxdepth 1 -exec stat {} +"

deny "fd --base-directory the root" "fd --base-directory ~/himmel_tmp ."
deny "fd --base-directory= the root" "fd --base-directory=~/himmel_tmp ."
allow "fd --base-directory a ticket directory" "fd --base-directory ~/himmel_tmp/ticket-a ."
allow "fd -d 1 --base-directory the root" "fd -d 1 --base-directory ~/himmel_tmp ."

deny "bash -o pipefail -c" "bash -o pipefail -c 'find ~/himmel_tmp -type f'"
deny "bash +o history -c" "bash +o history -c 'find ~/himmel_tmp -type f'"
deny "bash -O extglob -c" "bash -O extglob -c 'find ~/himmel_tmp -type f'"
deny "bash --norc -c" "bash --norc -c 'find ~/himmel_tmp -type f'"
deny "bash --rcfile FILE -c" "bash --rcfile /dev/null -c 'find ~/himmel_tmp -type f'"
deny "sh -e -u -c" "sh -e -u -c 'find ~/himmel_tmp -type f'"
allow "bash -o pipefail -c on a bounded command" "bash -o pipefail -c 'ls ~/himmel_tmp'"

allow "ack -g takes the file-name pattern" "ack -g himmel_tmp scripts/"
deny "ack -g pattern then the root" "ack -g foo ~/himmel_tmp"

deny "a substitution inherits the directory stack: popd with an empty stack stays in the root" "cd ~/himmel_tmp && pushd /srv && x=\"\$(popd && popd && find .)\""
deny "a substitution inherits the directory stack and popd returns to the root" "cd ~/himmel_tmp && pushd /srv && x=\"\$(popd && find .)\""
allow "a substitution inherits the stack and popd leaves the root" "cd /srv && pushd ~/himmel_tmp && x=\"\$(popd && find . -type f)\""
allow "a substitution does not change the parent directory flag" "cd ~/himmel_tmp && pushd /srv && x=\"\$(popd)\" && find . -type f"
deny "popd with an empty stack in the root then find ." "cd ~/himmel_tmp && popd; find ."
allow "popd with an empty stack elsewhere then find ." "cd /srv && popd; find . -type f"

deny "pushd -n leaves the directory unchanged" "cd ~/himmel_tmp && pushd -n /srv && find ."
allow "pushd -n of the root leaves the directory elsewhere" "cd /srv && pushd -n ~/himmel_tmp && find . -type f"
deny "pushd -n then popd comes back to the pushed root" "cd /srv && pushd -n ~/himmel_tmp && popd && find . -type f"
allow "popd -n drops the entry without changing directory" "cd ~/himmel_tmp && pushd /srv && popd -n && find . -type f"
deny "popd -n keeps the root after pushing it" "cd /srv && pushd ~/himmel_tmp && popd -n && find . -type f"

deny "cd ././ stays in the root" "cd ~/himmel_tmp && cd ././ && find ."
deny "cd .///./. stays in the root" "cd ~/himmel_tmp && cd .///./. && find ."
deny "find ././ in the root" "cd ~/himmel_tmp && find ././ -type f"
allow "cd ././.. leaves the root" "cd ~/himmel_tmp && cd ././.. && find . -type f"
allow "cd / is not the current directory" "cd ~/himmel_tmp && cd / && find . -type f"

deny "an ANSI-C quoted ) inside a substitution" "echo \"\$(grep -r \$'isn\\'t)' ~/himmel_tmp)\""
allow "an ANSI-C quoted ) in a substitution on a repo path" "echo \"\$(grep -rn \$'isn\\'t)' scripts/)\""

deny "fd -x arguments are not a depth bound" "fd --base-directory ~/himmel_tmp . -x echo -d 1"
deny "fd -X arguments are not a depth bound" "fd --base-directory ~/himmel_tmp . -X echo --max-depth 1"
deny "fd --exec arguments are not a depth bound" "fd --base-directory ~/himmel_tmp . --exec echo -d 1"
deny "fd --exec-batch arguments are not a depth bound" "fd --base-directory ~/himmel_tmp . --exec-batch echo -d 1"
allow "fd -d before -x is a depth bound" "fd -d 1 --base-directory ~/himmel_tmp . -x echo"
allow "fd -d after the -x terminator is a depth bound" "fd --base-directory ~/himmel_tmp . -x echo \\; -d 1"

deny "a clustered -euo with its option name then -c" "bash -euo pipefail -c 'find ~/himmel_tmp -type f'"
deny "a clustered -ec" "bash -ec 'find ~/himmel_tmp -type f'"
deny "a clustered -eo then -c" "bash -eo pipefail -c 'find ~/himmel_tmp -type f'"
deny "a clustered +eo then -c" "sh +eo pipefail -c 'find ~/himmel_tmp -type f'"
allow "a clustered -euo then -c on a bounded command" "bash -euo pipefail -c 'ls ~/himmel_tmp'"
allow "a clustered -ec on a bounded command" "bash -ec 'find ~/himmel_tmp -maxdepth 1'"

deny "an unquoted substitution's popd does not change the parent stack" "cd /srv && pushd ~/himmel_tmp && x=\$(popd) && find ."
deny "a backtick substitution's popd does not change the parent stack" "cd /srv && pushd ~/himmel_tmp && x=\`popd\` && find ."
deny "a cd inside an unquoted substitution does not leave the parent root" "cd ~/himmel_tmp && x=\$(cd /srv) && find ."
allow "a cd to the root inside an unquoted substitution does not enter it" "cd /srv && x=\$(cd ~/himmel_tmp) && find . -type f"
deny "an unquoted substitution holding a walk" "n=\$(find ~/himmel_tmp -type f | wc -l)"
deny "a backtick substitution holding a walk" "n=\`find ~/himmel_tmp -type f\`"
allow "an unquoted substitution holding a bounded listing" "echo \$(ls ~/himmel_tmp | wc -l)"

deny "popd -n +2 then popd returns to the root" "cd /srv && pushd ~/himmel_tmp && pushd / && popd -n +2 && popd && find ."
deny "pushd +1 rotates the root to the front" "cd ~/himmel_tmp && pushd /srv && pushd +1 && find ."
deny "pushd -0 rotates the last entry to the front" "cd ~/himmel_tmp && pushd /srv && pushd -0 && find ."
allow "pushd -n +1 keeps the current directory" "cd ~/himmel_tmp && pushd /srv && pushd -n +1 && find . -type f"
allow "popd +0 leaves the root for the next entry" "cd /srv && pushd ~/himmel_tmp && popd +0 && find . -type f"
allow "popd +1 removes the root entry and stays elsewhere" "cd ~/himmel_tmp && pushd /srv && popd +1 && find . -type f"
deny "popd +2 removes the last entry then popd returns to the root" "cd /srv && pushd ~/himmel_tmp && pushd / && popd +2 && popd && find ."
deny "popd with an out-of-range index changes nothing" "cd ~/himmel_tmp && popd +5 && find ."
deny "pushd with an out-of-range index changes nothing" "cd ~/himmel_tmp && pushd +3 && find ."
deny "pushd with no argument swaps the top two" "cd /srv && pushd ~/himmel_tmp && pushd / && pushd && find ."

deny "fd -Hx clustered exec arguments are not a depth bound" "fd --base-directory ~/himmel_tmp . -Hx echo -d 1"
deny "fd -HX clustered exec arguments are not a depth bound" "fd --base-directory ~/himmel_tmp . -HX echo --max-depth 1"
allow "fd -d before a clustered -Hx is a depth bound" "fd -d 1 --base-directory ~/himmel_tmp . -Hx echo"
allow "fd -d after a clustered -Hx terminator is a depth bound" "fd --base-directory ~/himmel_tmp . -Hx echo \\; -d 1"
deny "fd -- ends options so -x is the pattern" "fd -- -x ~/himmel_tmp"
allow "fd -d 1 then -- with -x as the pattern" "fd -d 1 -- -x ~/himmel_tmp"

deny "bash -ec -- then the command" "bash -ec -- 'find ~/himmel_tmp'"
deny "bash -c -e -- then the command" "bash -c -e -- 'find ~/himmel_tmp'"
deny "bash -c -e then the command" "bash -c -e 'find ~/himmel_tmp'"
deny "bash -ec -o pipefail -- then the command" "bash -ec -o pipefail -- 'find ~/himmel_tmp'"
deny "bash -euoc pipefail -- then the command" "bash -euoc pipefail -- 'find ~/himmel_tmp'"
allow "bash -ec -- then a bounded command" "bash -ec -- 'ls ~/himmel_tmp'"
deny "bash -ec - ends options so the next word is the command" "bash -ec - 'find ~/himmel_tmp'"
allow "bash -ec - then a bounded command" "bash -ec - 'ls ~/himmel_tmp'"

sub='x=$'
deny "a case pattern paren inside a substitution does not close it" "cd ~/himmel_tmp && $sub(case a in a) :;; esac; cd /srv) && find ."
deny "a case pattern with a leading paren inside a substitution" "cd ~/himmel_tmp && $sub(case a in (a) :;; esac; cd /srv) && find ."
deny "a nested case inside a substitution" "cd ~/himmel_tmp && $sub(case a in a) case b in b) :;; esac;; esac; cd /srv) && find ."
allow "a cd after a closed case substitution is real" "cd ~/himmel_tmp && $sub(case a in a) :;; esac) && cd /srv && find ."
allow "the word case as an argument is not a case clause" "cd ~/himmel_tmp && x=\$(echo case) && cd /srv && find ."

deny "a substitution three levels down" "bash -c 'x=\$(echo \$(find ~/himmel_tmp))'"
nest='find ~/himmel_tmp'
for _ in 1 2 3 4 5 6 7 8 9; do nest="echo \$($nest)"; done
deny "a walk nested past the recursion cap is flat-checked" "$nest"
nest='ls ~/himmel_tmp'
for _ in 1 2 3 4 5 6 7 8 9; do nest="echo \$($nest)"; done
allow "a bounded probe nested past the recursion cap" "$nest"

deny "dirs -c drops the saved stack" "cd /srv && pushd ~/himmel_tmp && dirs -c && pushd / && pushd -0 && find ."
deny "dirs -cp in a cluster drops the saved stack" "cd /srv && pushd ~/himmel_tmp && dirs -cp && pushd / && pushd -0 && find ."
ds='$'
deny "esac as an argument does not close a case clause" "find ${ds}(case a in a) echo esac;; b) :;; esac) ~/himmel_tmp"
deny "case=ok is an assignment, not a case clause" "find ${ds}(case=ok) ~/himmel_tmp"
allow "case=ok does not swallow a later -maxdepth" "find ~/himmel_tmp ${ds}(case=ok) -maxdepth 1"
allow "a bounded find after a case substitution" "find ${ds}(case a in a) :;; esac) ~/himmel_tmp -maxdepth 1"

nest='find .'
for _ in 1 2 3 4 5 6 7 8 9; do nest="echo \$($nest)"; done
deny "the recursion cap keeps the inherited root" "cd ~/himmel_tmp && $nest"
allow "the recursion cap with no root in play" "cd /srv && $nest"
nest='ls -R ~/himmel_tmp'
for _ in 1 2 3 4 5 6 7 8 9; do nest="echo \$($nest)"; done
deny "the recursion cap denies a recursive ls" "$nest"
nest='ls --recursive ~/himmel_tmp'
for _ in 1 2 3 4 5 6 7 8 9; do nest="echo \$($nest)"; done
deny "the recursion cap denies ls --recursive" "$nest"
nest='ls -la ~/himmel_tmp'
for _ in 1 2 3 4 5 6 7 8 9; do nest="echo \$($nest)"; done
allow "the recursion cap passes a plain ls" "$nest"

deny "a subshell group leaves the parent stack unchanged" "cd ~/himmel_tmp && pushd /srv && (dirs -c) && popd && find ."
deny "a subshell cd does not leave the root" "cd ~/himmel_tmp && (cd /srv) && find ."
allow "a subshell cd into the root does not move the parent" "cd /srv && (cd ~/himmel_tmp) && find ."
deny "a subshell inherits the parent root" "cd ~/himmel_tmp && (find .)"
deny "a subshell after if leaves the parent root" "cd ~/himmel_tmp && if (cd /srv); then find .; fi"
deny "a subshell after while leaves the parent root" "cd ~/himmel_tmp && while (cd /srv); do find .; done"
deny "a subshell after a bang leaves the parent root" "cd ~/himmel_tmp && ! (cd /srv) && find ."
allow "a subshell after if does not move the parent into the root" "cd /srv && if (cd ~/himmel_tmp); then find .; fi"
deny "a paren in a comment does not close a substitution" "cd ~/himmel_tmp && ${ds}(echo a # 1) inspect"$'\n'" cd /srv) && find ."
deny "a paren in a comment does not close a subshell" "cd ~/himmel_tmp && (echo a # 1) inspect"$'\n'" cd /srv) && find ."
allow "a hash inside a word is not a comment" "cd ~/himmel_tmp && ${ds}(echo a#b; cd /srv) && find . -maxdepth 1"
nest='ls -R ~/himmel_tmp; echo done'
for _ in 1 2 3 4 5 6 7 8 9; do nest="echo \$($nest)"; done
deny "the recursion cap reads a root followed by a semicolon" "$nest"
deny "esac then a redirect closes the case clause" "find ${ds}(case a in a) :;; esac>/dev/null) ~/himmel_tmp"
deny "a case clause ending in a redirect inside a subshell" "(case a in a) :;; esac>/dev/null) && find ~/himmel_tmp"
deny "a subshell after time leaves the parent root" "cd ~/himmel_tmp && if time (cd /srv); then find .; fi"
deny "a subshell after time -p leaves the parent root" "cd ~/himmel_tmp && if time -p (cd /srv); then find .; fi"
deny "an escaped blank before a hash is not a comment" "cd ~/himmel_tmp && (echo a\\ #b; cd /srv) && find ."
allow "an unescaped blank before a hash is a comment" "cd /srv && (echo a #b) && find ."
nest='ls -R ~/himmel_tmp>/dev/null'
for _ in 1 2 3 4 5 6 7 8 9; do nest="echo \$($nest)"; done
deny "the recursion cap reads a root followed by a redirect" "$nest"
deny "a negated case clause keeps command position" "cd ~/himmel_tmp && ( ! case a in a) cd /srv;; esac>/dev/null ); find ."
deny "an attached redirect does not hide the root" "find ~/himmel_tmp>/dev/null"
deny "an fd redirect does not hide the root" "find ~/himmel_tmp 2>/dev/null"
deny "1> after -maxdepth is a redirect, so -maxdepth has no value" "find ~/himmel_tmp -maxdepth 1>/dev/null"
allow "a spaced redirect after -maxdepth is a bounded probe" "find ~/himmel_tmp -maxdepth 1 >/dev/null"
allow "an attached stderr redirect after -maxdepth is a bounded probe" "find ~/himmel_tmp -maxdepth 1 2>/dev/null"
allow "a bounded find with 2>&1" "find ~/himmel_tmp -maxdepth 2 2>&1"

deny "a conditional cd keeps the root" "cd ~/himmel_tmp && if cd /srv/cache; then :; fi && find ."
deny "an or-list cd keeps the root" "cd ~/himmel_tmp && cd /srv/cache || true; find ."
deny "a cd in a then branch keeps the root" "cd ~/himmel_tmp; if true; then cd /srv; fi; find ."
deny "a conditional cd into the root may have run" "cd /srv && if cd ~/himmel_tmp; then :; fi; find ."
allow "an and-list cd leaves the root" "cd ~/himmel_tmp && cd /srv/cache && find ."

deny "cd - returns to the root" "cd ~/himmel_tmp && cd /srv && cd - && find ."
allow "cd - returns to the directory outside the root" "cd /srv && cd ~/himmel_tmp && cd - && find ."

deny "an interpreter walk of . inside the root" "cd ~/himmel_tmp && python3 -c 'import os; list(os.walk(\".\"))'"
allow "an interpreter walk of . outside the root" "cd /srv && python3 -c 'import os; list(os.walk(\".\"))'"

deny "an unquoted heredoc runs its substitution" "cat <<EOF"$'\n'"${ds}(find ~/himmel_tmp -type f)"$'\n'"EOF"
deny "an unquoted dash heredoc runs its substitution" "cat <<-EOF"$'\n'$'\t'"${ds}(find ~/himmel_tmp -type f)"$'\n'$'\t'"EOF"
deny "an unquoted heredoc runs its backtick" "cat <<EOF"$'\n'"\`find ~/himmel_tmp -type f\`"$'\n'"EOF"
allow "a single-quoted heredoc is text" "cat <<'EOF'"$'\n'"${ds}(find ~/himmel_tmp -type f)"$'\n'"EOF"
allow "a backslash heredoc is text" "cat <<\\EOF"$'\n'"${ds}(find ~/himmel_tmp -type f)"$'\n'"EOF"
allow "an unquoted heredoc with a bounded substitution" "cat <<EOF"$'\n'"${ds}(find ~/himmel_tmp -maxdepth 1)"$'\n'"EOF"

deny "rg last --max-depth wins" "rg --max-depth 1 --max-depth 10 foo ~/himmel_tmp"
allow "rg last --max-depth bounds it" "rg --max-depth 10 --max-depth 1 foo ~/himmel_tmp"
deny "fd last -d wins" "fd -d 1 -d 9 . ~/himmel_tmp"
deny "tree last -L wins" "tree -L 1 -L 9 ~/himmel_tmp"

deny "timeout --signal takes a value" "timeout --signal INT 30s find ~/himmel_tmp -type f"
deny "timeout -s and -k take values" "timeout -s KILL -k 5 30s find ~/himmel_tmp -type f"
deny "env -u and -C take values" "env -u FOO -C /srv find ~/himmel_tmp -type f"
allow "a bounded find behind timeout --signal" "timeout --signal INT 30s find ~/himmel_tmp -maxdepth 1"

allow "readdirSync with recursive false lists one level" "node -e \"require('fs').readdirSync(process.env.HOME+'/himmel_tmp',{recursive:false})\""
deny "readdirSync with recursive true walks" "node -e \"require('fs').readdirSync(process.env.HOME+'/himmel_tmp',{recursive:true})\""
deny "readdirSync with recursive 1 walks" "node -e \"require('fs').readdirSync(process.env.HOME+'/himmel_tmp',{recursive: 1})\""
allow "dirs -p leaves the stack alone" "cd /srv && pushd ~/himmel_tmp && dirs -p && pushd / && popd && cd /srv && find ."

root_cwd=/home/o/himmel_tmp
PAYLOAD_CWD=$root_cwd deny "a pathless find from a Bash call whose cwd is the root" "find ."
PAYLOAD_CWD=$root_cwd deny "a pathless find with no root text at all" "find -type f"
PAYLOAD_CWD=$root_cwd deny "a grep -r with no path from a root cwd" "grep -r TODO"
PAYLOAD_CWD=$root_cwd allow "a bounded find from a root cwd" "find . -maxdepth 1"
PAYLOAD_CWD=$root_cwd allow "ls from a root cwd" "ls"
PAYLOAD_CWD=$root_cwd allow "a find of a subdirectory from a root cwd" "find ticket-a -type f"
PAYLOAD_CWD=$root_cwd/ticket-a allow "a find from a ticket directory cwd" "find . -type f"
PAYLOAD_CWD=$root_cwd/ticket-a deny "a find of .. from a ticket directory cwd" "find .. -type f"
PAYLOAD_CWD=/srv allow "a find from a cwd outside the root" "find . -type f"
PAYLOAD_CWD=$root_cwd deny "cd .. back into the root from a root cwd child" "cd ticket-a && cd .. && find ."
deny "a quote-split root name" "find \"\$HOME\"/himmel_\"tmp\" -type f"
deny "a backslash-split root name" "find ~/himmel_\\tmp -type f"
deny "a single-quote-split root name" "grep -r TODO ~/himmel_'tmp'"
allow "a bounded find of a quote-split root name" "find \"\$HOME\"/himmel_\"tmp\" -maxdepth 1"
allow "a quote-split name that is not the root" "find \"\$HOME\"/himmel_\"tmp2\" -type f"
pad=$(head -c 40000 /dev/zero | tr '\0' x)
deny "an oversized command with a walk behind a long comment" "# $pad"$'\n'"find ~/himmel_tmp -type f"
deny "an oversized command with a walk before a long comment" "find ~/himmel_tmp -type f # $pad"
deny "an oversized command with a continuation inside the tool name" "fi\\"$'\n'"nd ~/himmel_tmp -type f # $pad"
allow "an oversized command that names the root with no walk tool" "echo ~/himmel_tmp # $pad"
allow "an oversized command with a tool and no root" "find /srv -type f # $pad"
deny "an oversized command naming the root beside a bounded find is refused too" "find ~/himmel_tmp -maxdepth 1 # $pad"

deny "a redirect target is not a find path" "cd ~/himmel_tmp && find >out"
deny "an fd redirect target is not a find path" "cd ~/himmel_tmp && find 2>/dev/null"
deny "an append redirect target is not a find path" "cd ~/himmel_tmp && find >>out -type f"
deny "an input redirect target is not a find path" "cd ~/himmel_tmp && find <in"
deny "a spaced redirect target is not a find path" "cd ~/himmel_tmp && find > out"
allow "a find path beside a redirect stays the path" "cd ~/himmel_tmp && find ticket-a >out"
allow "a bounded find with a redirect" "find ~/himmel_tmp -maxdepth 1 >out"

deny "a cd inside a pipeline does not leave the root" "cd ~/himmel_tmp && cd /srv | cat; find ."
deny "a cd in the background does not leave the root" "cd ~/himmel_tmp && cd /srv & find ."
allow "a cd into the root inside a pipeline does not enter it" "cd /srv && cd ~/himmel_tmp | cat; find ."
allow "a cd then a find in the same list still leaves the root" "cd ~/himmel_tmp && cd /srv && cat x | wc -l; find ."
deny "a find stage of a pipeline still sees the root" "cd ~/himmel_tmp && cat x | find ."

deny "cd .. out of a ticket directory restores the root" "cd ~/himmel_tmp/ticket-a && cd .. && find ."
deny "cd ../ restores the root" "cd ~/himmel_tmp/ticket-a/ && cd ../ && find ."
deny "two cd .. from a nested directory restore the root" "cd ~/himmel_tmp/a/b && cd ../.. && find ."
deny "a relative cd chain returns to the root" "cd ~/himmel_tmp && cd a && cd b && cd ../.. && find ."
deny "find .. from a ticket directory reads the root" "cd ~/himmel_tmp/ticket-a && find .."
deny "a find path that climbs back to the root" "cd ~/himmel_tmp && find ticket-a/.. -type f"
allow "one cd .. from a nested directory stays below the root" "cd ~/himmel_tmp/a/b && cd .. && find ."
allow "cd .. from the root leaves it" "cd ~/himmel_tmp && cd .. && find ."
allow "a find of . inside a ticket directory" "cd ~/himmel_tmp/ticket-a && find ."

deny "a heredoc fed to bash is shell input" "bash <<EOF"$'\n'"find ~/himmel_tmp -type f"$'\n'"EOF"
deny "a quoted heredoc fed to sh is shell input" "sh <<'EOF'"$'\n'"find ~/himmel_tmp -type f"$'\n'"EOF"
deny "a heredoc piped into bash is shell input" "cat <<EOF | bash"$'\n'"find ~/himmel_tmp -type f"$'\n'"EOF"
deny "a heredoc fed to bash -s is shell input" "bash -s <<EOF"$'\n'"find ~/himmel_tmp -type f"$'\n'"EOF"
deny "a heredoc fed to zsh keeps the directory" "cd ~/himmel_tmp && zsh <<EOF"$'\n'"find ."$'\n'"EOF"
allow "a heredoc fed to cat is text" "cat <<EOF"$'\n'"find ~/himmel_tmp -type f"$'\n'"EOF"
allow "a heredoc fed to a script file is not shell input" "bash run.sh <<EOF"$'\n'"find ~/himmel_tmp -type f"$'\n'"EOF"
allow "a bounded find in a heredoc fed to bash" "bash <<EOF"$'\n'"find ~/himmel_tmp -maxdepth 1"$'\n'"EOF"

deny "env -C sets the directory of the wrapped command" "env -C ~/himmel_tmp find ."
deny "env --chdir sets the directory of the wrapped command" "env --chdir ~/himmel_tmp find . -type f"
deny "env --chdir= sets the directory of the wrapped command" "env --chdir=~/himmel_tmp find ."
deny "env -C with a joined directory" "env -C/home/o/himmel_tmp find ."
allow "env -C leaves the root for the wrapped command" "cd ~/himmel_tmp && env -C /srv find ."
allow "env -C leaves the shell directory alone for a later command" "cd /srv && env -C ~/himmel_tmp true; find ."
deny "env -C to a subdirectory then a find .. reads the root" "env -C ~/himmel_tmp/ticket-a find .."
deny "the shell directory survives an env -C elsewhere" "cd ~/himmel_tmp && env -C /srv true; find ."

deny "stdbuf -o takes a value" "stdbuf -o L find ~/himmel_tmp -type f"
deny "stdbuf --output takes a value" "stdbuf --output L find ~/himmel_tmp -type f"
deny "nice -n takes a value" "nice -n x find ~/himmel_tmp -type f"
deny "ionice -c takes a value" "ionice -c best-effort -n 7 find ~/himmel_tmp -type f"
deny "timeout -k and -s take values" "timeout -k 5 -s KILL 30 find ~/himmel_tmp -type f"
deny "sudo -u takes a value" "sudo -u root find ~/himmel_tmp -type f"
deny "xargs -I takes a value" "xargs -I X find ~/himmel_tmp -type f"
allow "a bounded find behind stdbuf -o" "stdbuf -o L find ~/himmel_tmp -maxdepth 1"

allow "os.walk of a plain subdirectory from the root" "cd ~/himmel_tmp && python3 -c 'import os; list(os.walk(\"ticket-a\"))'"
allow "os.walk of a nested subdirectory from the root" "cd ~/himmel_tmp && python3 -c \"import os; list(os.walk('ticket-a/logs'))\""
deny "os.walk of the parent from the root" "cd ~/himmel_tmp && python3 -c 'import os; list(os.walk(\"..\"))'"
deny "os.walk climbing back to the root" "cd ~/himmel_tmp && python3 -c 'import os; list(os.walk(\"ticket-a/..\"))'"
deny "os.walk of a variable from the root" "cd ~/himmel_tmp && python3 -c 'import os; d=\".\"; list(os.walk(d))'"
deny "os.walk of a subdirectory beside an os.walk of the root" "cd ~/himmel_tmp && python3 -c 'import os; list(os.walk(\"a\")); list(os.walk(\".\"))'"
deny "os.walk of the himmel_tmp name" "cd ~ && python3 -c 'import os; list(os.walk(\"himmel_tmp\"))'"

allow "a piped rg searches its stdin" "cd ~/himmel_tmp && cat x | rg foo"
allow "a piped rg with a pattern option searches its stdin" "cd ~/himmel_tmp && cat x | rg -e foo"
deny "an rg with no pipe searches the root" "cd ~/himmel_tmp && rg foo"
deny "the first stage of a pipe has no piped input" "cd ~/himmel_tmp && rg foo | head"
deny "a piped rg --files still lists the root" "cd ~/himmel_tmp && cat x | rg --files"
deny "a piped grep -r still searches the root" "cd ~/himmel_tmp && cat x | grep -r foo"
deny "a piped rg with a root path still searches the root" "cat x | rg foo ~/himmel_tmp"

PAYLOAD_CWD=$root_cwd/ticket-a deny "an oversized find .. from a ticket directory cwd" "find .. # $pad"
PAYLOAD_CWD=$root_cwd/ticket-a deny "an oversized grep -r from a ticket directory cwd" "grep -r x ../ # $pad"
PAYLOAD_CWD=$root_cwd deny "an oversized find from a root cwd" "find . # $pad"
PAYLOAD_CWD=$root_cwd/ticket-a allow "an oversized command with no walk tool from a ticket cwd" "echo hi # $pad"
PAYLOAD_CWD=/srv allow "an oversized find from a cwd outside the root" "find .. # $pad"

deny "an interpreter walk of a quote-split root argument" "python3 -c 'import os,sys; print(list(os.walk(sys.argv[1])))' ~/himmel_\"tmp\""
deny "an interpreter walk of a backslash-split root argument" "python3 -c 'import os,sys; print(list(os.walk(sys.argv[1])))' ~/himmel_\\tmp"
allow "an interpreter walk of a quote-split ticket directory" "python3 -c 'import os,sys; print(list(os.walk(sys.argv[1])))' ~/himmel_\"tmp\"/ticket-a"

deny "an fd dup keeps the find path in one segment" "find 2>&1 ~/himmel_tmp -type f"
deny "a >&2 dup keeps the find path in one segment" "find >&2 ~/himmel_tmp -type f"
deny "a <&0 dup keeps the find path in one segment" "find <&0 ~/himmel_tmp -type f"
deny "a &> redirect target is not a find path" "cd ~/himmel_tmp && find &>out"
amp='&'
deny "an ${amp}>> redirect target is not a find path" "cd ~/himmel_tmp && find ${amp}>>out"
deny "a >& file target is not a find path" "cd ~/himmel_tmp && find >&out"
allow "a bounded find with an fd dup" "find ~/himmel_tmp -maxdepth 1 2>&1"
allow "a find of a ticket directory with an fd dup" "find ~/himmel_tmp/ticket-a -type f 2>&1"
allow "a find outside the root with an fd dup" "cd /srv && find . 2>&1 >/dev/null"
deny "a background command still splits after an fd dup" "cd ~/himmel_tmp && true 2>&1 & find ."

deny "a brace group that feeds a pipe keeps the root" "cd ~/himmel_tmp && { cd /; printf x; } | cat; find ."
deny "a nested brace group that feeds a pipe keeps the root" "cd ~/himmel_tmp && { { cd /; }; printf x; } | cat; find ."
deny "a brace group run in the background keeps the root" "cd ~/himmel_tmp && { cd /; } & find ."
deny "a brace group fed by a pipe keeps the root" "cd ~/himmel_tmp && cat x | { cd /; cat; }; find ."
allow "a brace group in the shell leaves the root" "cd ~/himmel_tmp && { cd /srv; } && find ."
allow "a brace group in the shell keeps a cd out of the root" "cd /srv && { cd /srv/cache; } && find ."
allow "a piped brace group does not enter the root" "cd /srv && { cd ~/himmel_tmp; } | cat; find ."

d11=a/b/c/d/e/f/g/h/i/j/k
up10=../../../../../../../../../..
deny "eleven levels down and eleven cd .. back is the root" "cd ~/himmel_tmp/$d11 && cd $up10/.. && find ."
allow "eleven levels down and ten cd .. back is below the root" "cd ~/himmel_tmp/$d11 && cd $up10 && find ."
deny "a find path eleven levels up reaches the root" "cd ~/himmel_tmp/$d11 && find $up10/.. -type f"
deny "pushd to a deep directory and cd .. back to the root" "pushd ~/himmel_tmp/$d11 && cd $up10/.. && find ."
deny "popd restores a multi-digit entry below the root" "cd /srv && pushd ~/himmel_tmp/$d11 && pushd /srv && popd && cd $up10/.. && find ."
allow "popd back to a deep entry stays below the root" "cd /srv && pushd ~/himmel_tmp/$d11 && pushd /srv && popd && find ."

deny "bash -s with positional arguments reads its script from stdin" "bash -s -- ticket <<'EOF'"$'\n'"find ~/himmel_tmp -type f"$'\n'"EOF"
deny "bash -s with a positional argument and no dashes" "bash -s ticket <<EOF"$'\n'"find ~/himmel_tmp -type f"$'\n'"EOF"
deny "sh -s with a positional argument" "sh -s x <<EOF"$'\n'"find ~/himmel_tmp -type f"$'\n'"EOF"
allow "a bounded find in a bash -s heredoc" "bash -s -- ticket <<'EOF'"$'\n'"find ~/himmel_tmp -maxdepth 1"$'\n'"EOF"
allow "a script operand without -s is not shell input" "bash run.sh ticket <<EOF"$'\n'"find ~/himmel_tmp -type f"$'\n'"EOF"

deny "env -C composes with a second env -C ." "env -C ~/himmel_tmp env -C . find ."
deny "env -C composes with a second env -C .." "env -C ~/himmel_tmp/ticket-a env -C .. find ."
deny "env --chdir composes with env -C" "env --chdir=~/himmel_tmp env -C ./ find ."
allow "env -C composes into a subdirectory" "env -C ~/himmel_tmp env -C ticket-a find ."
allow "env -C composes out of the root" "env -C ~/himmel_tmp env -C /srv find ."

deny "xargs -l with no value does not consume the command" "cd ~/himmel_tmp && printf x | xargs -l find"
deny "xargs -i with no value does not consume the command" "xargs -i find ~/himmel_tmp -type f"
deny "xargs -e with no value does not consume the command" "xargs -e find ~/himmel_tmp -type f"
deny "xargs -L takes a value" "xargs -L 1 find ~/himmel_tmp -type f"
deny "xargs -I takes a value beside -l" "xargs -l -I X find ~/himmel_tmp -type f"
allow "a bounded find behind xargs -l" "xargs -l find ~/himmel_tmp -maxdepth 1"

deny "a piped ack --nofilter searches the root" "cd ~/himmel_tmp && printf x | ack --nofilter needle"
deny "an ack --nofilter with no pipe searches the root" "cd ~/himmel_tmp && ack --nofilter needle"
allow "a piped ack searches its stdin" "cd ~/himmel_tmp && printf x | ack needle"

deny "an adjacent ${amp}> keeps the dot a path" "cd ~/himmel_tmp && find .${amp}>/dev/null"
deny "an adjacent ${amp}>> keeps the dot a path" "cd ~/himmel_tmp && find .${amp}>>out"
deny "an adjacent ${amp}> after a root path" "find ~/himmel_tmp${amp}>/dev/null"
allow "an adjacent ${amp}> outside the root" "cd /srv && find .${amp}>/dev/null"
allow "a bounded find with an adjacent ${amp}>" "cd ~/himmel_tmp && find . -maxdepth 1 ${amp}>/dev/null"
deny "a spaced 2>& 1 consumes the 1" "cd ~/himmel_tmp && find 2>& 1"
deny "a spaced <& 0 consumes the 0" "cd ~/himmel_tmp && find <& 0"
deny "a spaced >& file consumes the file" "cd ~/himmel_tmp && find >& out"
allow "a spaced 2>& 1 beside a ticket path" "cd ~/himmel_tmp && find ticket-a 2>& 1"

PAYLOAD_CWD=$root_cwd/a deny "a pipe-fed group keeps its cd .. for the find inside" "printf x | { cd ..; find .; }"
allow "a pipe-fed group keeps its cd into a ticket directory" "cd ~/himmel_tmp && printf x | { cd a; find .; }"
deny "a pipe-fed group is restored where it closes" "cd ~/himmel_tmp && printf x | { cd /srv; cat; }; find ."
allow "a pipe-fed group that enters the root does not leak out" "cd /srv && printf x | { cd ~/himmel_tmp; cat; }; find ."

deny "two braces in one segment are both counted" "cd ~/himmel_tmp && { cd /; { { :; }; }; } | cat; find ."
deny "braces opened and closed in one segment each count" "cd ~/himmel_tmp && { { :; } ; cd /; } | cat; find ."
allow "two braces in one segment with a piped group entering the root" "cd /srv && { cd ~/himmel_tmp; { { :; }; }; } | cat; find ."

deny "a heredoc whose pipeline continues belongs to its bash -s" "bash -s -- ticket <<'EOF' | cat"$'\n'"find ~/himmel_tmp -type f"$'\n'"EOF"
deny "a heredoc fed to bash with a pipe after it" "bash <<EOF | cat"$'\n'"find ~/himmel_tmp -type f"$'\n'"EOF"
deny "a heredoc fed to bash -s with a pipe after it" "bash -s <<EOF | cat"$'\n'"find ~/himmel_tmp -type f"$'\n'"EOF"
allow "a bounded find in a heredoc fed to bash with a pipe after it" "bash -s -- ticket <<'EOF' | cat"$'\n'"find ~/himmel_tmp -maxdepth 1"$'\n'"EOF"
allow "a heredoc fed to cat then to bash -c reads only the -c text" "cat <<EOF | bash -c true"$'\n'"find ~/himmel_tmp -type f"$'\n'"EOF"
allow "heredoc body words are not arguments of the tool" "cd /srv && grep -r x <<EOF"$'\n'"$HOME/himmel_tmp"$'\n'"EOF"

deny "a clustered env -iC takes the directory word" "env -iC ~/himmel_tmp find ."
PAYLOAD_CWD=$root_cwd deny "a clustered env -iC . keeps the root" "env -iC . /usr/bin/find ."
deny "a clustered env -iC with an inline directory" "env -iC/home/o/himmel_tmp find ."
deny "an env -iu value is skipped before -C" "env -iu X -C ~/himmel_tmp find ."
deny "an env -u value is skipped before -C" "env -u X -C ~/himmel_tmp find ."
allow "a clustered env -iC leaves the root" "cd ~/himmel_tmp && env -iC /srv find ."
allow "a clustered env -iC outside the root" "env -iC /srv find ."

deny "a cd left of an inner pipe in a pipe-fed group does not persist" "cd ~/himmel_tmp && printf x | { cd / | cat; find .; }"
deny "a cd left of an inner pipe in a piped group does not persist" "cd ~/himmel_tmp && { cd / | cat; find .; } | cat"
allow "a cd that is only pipe-fed persists inside its group" "cd ~/himmel_tmp && printf x | { cd a; find .; }"
deny "a cd left of an inner pipe into a ticket directory does not enter it" "cd ~/himmel_tmp && printf x | { cd a | cat; find .; }; true"

PAYLOAD_CWD=$root_cwd/a deny "a nested group inside a pipe-fed group keeps its cd" "printf x | { { cd ..; }; find .; }"
PAYLOAD_CWD=$root_cwd/a deny "a doubly nested group inside a pipe-fed group keeps its cd" "printf x | { { { cd ..; }; }; find .; }"
allow "a nested group inside a pipe-fed group enters a ticket directory" "cd ~/himmel_tmp && printf x | { { cd a; }; find .; }"
deny "a pipe-fed group is still restored at its own close" "cd ~/himmel_tmp && printf x | { { cd /srv; }; true; }; find ."

deny "a closing brace with a redirect before a pipe" "cd ~/himmel_tmp && { cd /; }>/dev/null | cat; find ."
deny "a closing brace with an fd redirect before a pipe" "cd ~/himmel_tmp && { cd /; }2>&1 | cat; find ."
deny "a closing brace with a redirect before a background &" "cd ~/himmel_tmp && { cd /; }>/dev/null & find ."
allow "a closing brace with a redirect outside any pipe leaves the root" "cd ~/himmel_tmp && { cd /srv; }>/dev/null && find ."

allow "a heredoc delimiter is not shell input" "bash -s <<'find .' | cat"$'\n'":"$'\n'"find ."
PAYLOAD_CWD=$root_cwd allow "a heredoc delimiter is not shell input from a root cwd" "bash -s <<'find .' | cat"$'\n'":"$'\n'"find ."
PAYLOAD_CWD=$root_cwd allow "a heredoc delimiter is not shell input when unpipelined" "bash <<'find .'"$'\n'":"$'\n'"find ."
PAYLOAD_CWD=$root_cwd deny "a heredoc body before the delimiter is still shell input" "bash -s <<'EOF' | cat"$'\n'"find ."$'\n'"EOF"

deny "a heredoc reaches the middle bash of a pipeline" "cat <<'EOF' | bash -s | cat"$'\n'"find ~/himmel_tmp -type f"$'\n'"EOF"
deny "a heredoc reaches the middle sh behind two stages" "cat <<'EOF' | cat | sh | head"$'\n'"find ~/himmel_tmp -type f"$'\n'"EOF"
allow "a heredoc stops at a stage that is not piped" "cat <<'EOF'; bash -c true | cat"$'\n'"find ~/himmel_tmp -type f"$'\n'"EOF"
allow "a bounded heredoc body reaches the middle bash" "cat <<'EOF' | bash -s | cat"$'\n'"find ~/himmel_tmp -maxdepth 1"$'\n'"EOF"

PAYLOAD_CWD=$root_cwd deny "env -iS reads its string as the command" "env -iS /usr/bin/find ."
PAYLOAD_CWD=$root_cwd deny "env -S with an attached string composes -C" "env -S\"-C . find .\""
PAYLOAD_CWD=$root_cwd deny "env --split-string= composes -C" "env --split-string=\"-C . /usr/bin/find .\""
PAYLOAD_CWD=$root_cwd deny "env --split-string with a separate string" "env --split-string '-C . find .'"
deny "env -S names the root in its string" "env -S\"find ~/himmel_tmp -type f\""
deny "env -iS then more words" "env -iS \"find\" ~/himmel_tmp -type f"
PAYLOAD_CWD=$root_cwd allow "env -S that changes out of the root" "env -S\"-C /srv find .\""
PAYLOAD_CWD=$root_cwd allow "env --split-string= that changes out of the root" "env --split-string=\"-C /srv find .\""
allow "env -S with a bounded find" "env -S\"find ~/himmel_tmp -maxdepth 1\""

PAYLOAD_CWD=$root_cwd/a deny "a newline in a pipe-fed group keeps the cd for the next line" "printf x | { cd .."$'\n'"find .; }"
PAYLOAD_CWD=$root_cwd/a allow "a newline in a pipe-fed group that enters a deeper directory" "printf x | { cd sub"$'\n'"find .; }"
deny "a newline in a pipe-fed group is restored at its close" "cd ~/himmel_tmp && printf x | { cd /srv"$'\n'"true; }; find ."

deny "a heredoc reaches an env -S bash -s stage" "cat <<'EOF' | env -S 'bash -s' | cat"$'\n'"find ~/himmel_tmp -type f"$'\n'"EOF"
PAYLOAD_CWD=$root_cwd deny "a heredoc reaches an env -S bash -s stage from the root" "cat <<'EOF' | env -S 'bash -s' | cat"$'\n'"find ."$'\n'"EOF"
allow "a bounded heredoc body in an env -S bash -s stage" "cat <<'EOF' | env -S 'bash -s' | cat"$'\n'"find ~/himmel_tmp -maxdepth 1"$'\n'"EOF"
PAYLOAD_CWD=$root_cwd allow "env -S words are never split on a semicolon" "env -S 'echo hello; find .'"
PAYLOAD_CWD=$root_cwd allow "env -S words are never split on a pipe" "env -S 'echo find . | cat'"
PAYLOAD_CWD=$root_cwd deny "a find after an env -S echo on the next command" "env -S 'echo hello'; find ."
PAYLOAD_CWD=$root_cwd allow "env -S single quotes keep a space inside one word" "env -S \"echo 'a find .'\""
PAYLOAD_CWD=$root_cwd deny "env -S with a leading comment word is skipped" "env -S '#note' find ."
PAYLOAD_CWD=$root_cwd deny "env -S stops at an unquoted backslash-c and runs what came before" "env -S 'find\\c ignored' ."
PAYLOAD_CWD=$root_cwd allow "env -S stops at a backslash-c before the walk words" "env -S 'echo\\c find .'"
PAYLOAD_CWD=$root_cwd deny "env -S makes a backslash-n a real newline inside double quotes" "env -S 'bash -c \"true\\nfind .\"'"
PAYLOAD_CWD=$root_cwd deny "env -S makes a backslash-n a real newline unquoted" "env -S 'bash -c true\\nfind .'"
PAYLOAD_CWD=$root_cwd allow "env -S makes a backslash-t a blank, not a command boundary" "env -S 'bash -c \"true\\tfind .\"'"
PAYLOAD_CWD=$root_cwd allow "env -S backslash-v and backslash-f are plain characters in one word" "env -S 'echo a\\vb\\fc'"
PAYLOAD_CWD=$root_cwd deny "an oversized env -S whose backslash-n opens a find" "env -S 'bash -c \"true\\nfind .\"' # $pad"
PAYLOAD_CWD=$root_cwd allow "env -S single quotes keep a backslash-n literal" "env -S \"echo 'a\\nfind .'\""
PAYLOAD_CWD=$root_cwd allow "env -S single quotes keep a backslash-c literal" "env -S \"echo 'a\\cb' find .\""
PAYLOAD_CWD=$root_cwd allow "env -S single quotes unescape a backslash-quote" "env -S \"echo 'it\\'s'\""
PAYLOAD_CWD=$root_cwd deny "env -S backslash-underscore is a word separator unquoted" "env -S 'find\\_.'"
PAYLOAD_CWD=$root_cwd allow "env -S backslash-underscore is a space inside double quotes" "env -S 'echo \"find\\_.\"'"
PAYLOAD_CWD=$root_cwd deny "env -S backslash-hash is a literal hash that keeps the word" "env -S 'find \\#x .'"
deny "env -S expands a variable it can read outside single quotes" "env -S 'find ${ds}{HOME}/himmel_tmp -type f'"
deny "env -S expands a variable inside double quotes" "env -S 'find \"${ds}{HOME}/himmel_tmp\" -type f'"
allow "env -S keeps a variable literal inside single quotes" "env -S \"echo '${ds}{HOME}/himmel_tmp'\""
PAYLOAD_CWD=$root_cwd deny "env -S fails closed on a variable it cannot read in the root" "env -S 'echo ${ds}{NOSUCH_VAR_X}'"
PAYLOAD_CWD=/srv allow "env -S with a variable it cannot read outside the root" "env -S 'echo ${ds}{NOSUCH_VAR_X}'"
PAYLOAD_CWD=$root_cwd allow "env -S single-quoted unreadable variable is text" "env -S \"echo '${ds}{NOSUCH_VAR_X}'\""
PAYLOAD_CWD=$root_cwd deny "env -S never expands a hook-local variable name" "env -S 'fi${ds}{i}nd .'"
PAYLOAD_CWD=$root_cwd deny "env -S a hook-local variable name is unset in the environment" "env -S 'echo fi${ds}{i}nd'"
i=find PAYLOAD_CWD=$root_cwd deny "env -S an exported variable that shadows a parser local is never expanded" "env -S '${ds}{i} .'"
TWV=$'true\n' PAYLOAD_CWD=$root_cwd deny "env -S an exported value with a trailing newline is never expanded" "env -S 'bash -c \"${ds}{TWV}find .\"'"
PAYLOAD_CWD=$root_cwd/t1 deny "env -S a find with an unresolved variable operand from a ticket directory" "env -S 'find ${ds}{TARGET}'"
PAYLOAD_CWD=$root_cwd/t1 deny "env -S a grep -r with an unresolved variable operand from a ticket directory" "env -S 'grep -r x ${ds}{TARGET}'"
PAYLOAD_CWD=$root_cwd/t1 deny "env -S a command name split by a variable" "env -S 'fi${ds}{EMPTY}nd ${ds}{TARGET}'"
PAYLOAD_CWD=$root_cwd/t1 deny "env -S a command name that is only a variable" "env -S '${ds}{CMD} .'"
PAYLOAD_CWD=$root_cwd/t1 deny "env -S a shell given a variable body" "env -S 'bash -c ${ds}{CMD}'"
PAYLOAD_CWD=$root_cwd/t1 deny "env -S an inner env hides a variable command" "env -S 'env ${ds}{CMD} ..'"
PAYLOAD_CWD=$root_cwd/t1 deny "env -S -u takes its value before a variable command" "env -S '-u X ${ds}{CMD} ..'"
PAYLOAD_CWD=$root_cwd/t1 deny "env -S a variable chdir then a walk after the string" "env -S '--chdir=${ds}{TARGET}' find ."
PAYLOAD_CWD=$root_cwd/t1 deny "env -S path-qualified inner env hides a variable command" "env -S '/usr/bin/env ${ds}{CMD} ..'"
PAYLOAD_CWD=$root_cwd/t1 deny "env -S dynamic option flag hides a variable command" "env -S '-${ds}{OPT} X ${ds}{CMD} ..'"
PAYLOAD_CWD=$root_cwd/t1 deny "env -S unresolved chdir with interpreter" "env -S '--chdir=${ds}{TARGET}' python3 -c 'import os; list(os.walk(\".\"))'"
PAYLOAD_CWD=$root_cwd/t1 deny "env -S -u takes its value before a command with a variable operand" "env -S '-u X echo ${ds}{TARGET}'"
PAYLOAD_CWD=$root_cwd/t1 deny "env -S an inner env then a command with a variable operand" "env -S 'env echo ${ds}{TARGET}'"
PAYLOAD_CWD=$root_cwd/t1 deny "env -S an assignment then a command with a variable operand" "env -S 'FOO=1 echo ${ds}{TARGET}'"
PAYLOAD_CWD=/srv deny "env -S a find with an unresolved variable operand beside a root mention" "echo himmel_tmp; env -S 'find ${ds}{TARGET}'"
PAYLOAD_CWD=$root_cwd/t1 deny "env -S an echo with an unresolved variable operand from a ticket directory fails closed" "env -S 'echo ${ds}{TARGET}'"
PAYLOAD_CWD=$root_cwd allow "env -S double-quoted backslash-c is a GNU error, nothing runs" "env -S '\"find\\c\"' ."
deny "env -S with a double-quoted escaped space keeps one word" "env -S 'find \"/home/o/himmel_tmp\" -type f'"

allow "rg -d 2 bounds it" "rg -d 2 TODO ~/himmel_tmp"
allow "rg -d1 attached bounds it" "rg -d1 TODO ~/himmel_tmp"
deny "rg -d with a deep bound" "rg -d 5 TODO ~/himmel_tmp"
deny "find behind a path-qualified timeout" "/usr/bin/timeout 30 find ~/himmel_tmp -type f"
deny "find behind a path-qualified nice with an option value" "/usr/bin/nice -n 5 find ~/himmel_tmp -type f"
allow "a bounded find behind a path-qualified timeout" "/usr/bin/timeout 30 find ~/himmel_tmp -maxdepth 1"
deny "find behind time -f" "/usr/bin/time -f '%e' find ~/himmel_tmp -type f"
deny "find behind time -o" "/usr/bin/time -o out.txt find ~/himmel_tmp -type f"
deny "find behind time --format" "/usr/bin/time --format '%e' find ~/himmel_tmp -type f"
deny "env --split-string= ending in a wrapper-like path" "env --split-string='find /home/o/himmel_tmp -path */env'"
deny "find behind a clustered time -ao" "/usr/bin/time -ao out.txt find ~/himmel_tmp -type f"
deny "find behind a time -o with an attached value ending in f" "/usr/bin/time -o/x/of find ~/himmel_tmp -type f"
deny "find behind path-qualified env -i and timeout" "/usr/bin/env -i /usr/bin/timeout 5 find ~/himmel_tmp -type f"
allow "a bounded find behind a clustered time -ao" "/usr/bin/time -ao out.txt find ~/himmel_tmp -maxdepth 1"
deny "find behind an abbreviated time --form with a dash value" "/usr/bin/time --form -ao find /home/o/himmel_tmp"
deny "find behind an abbreviated time --form= value" "/usr/bin/time --form=%e find /home/o/himmel_tmp"
deny "env --split= abbreviation ending in a wrapper-like path" "env --split='find /home/o/himmel_tmp -path */env'"
deny "env --split abbreviation with a separate string" "env --split 'find /home/o/himmel_tmp -type f'"
allow "a bounded find behind an abbreviated time --form" "/usr/bin/time --form -ao find /home/o/himmel_tmp -maxdepth 1"
allow "a bounded find behind an abbreviated env --split=" "env --split='find /home/o/himmel_tmp -maxdepth 1'"

run_hook "$(bash_payload "find ~/himmel_tmp -type f")"
if ! grep -qF "du -sh" <<<"$out" && grep -qF "ls -la ~/himmel_tmp" <<<"$out" && grep -qF "stat" <<<"$out"; then
    echo "ok   deny text: the steer names ls, ls -la, stat and find -maxdepth, and no du -sh"; pass=$((pass + 1))
else
    echo "FAIL deny text: the steer is wrong"; printf '  out: %s\n' "$out"; fail=$((fail + 1))
fi

run_hook ''
if [ "$rc" = 0 ]; then echo "ok   allow: empty stdin"; pass=$((pass + 1)); else echo "FAIL allow: empty stdin (rc=$rc)"; fail=$((fail + 1)); fi
run_hook 'not json'
if [ "$rc" = 0 ]; then echo "ok   allow: malformed JSON (workflow guard fails open)"; pass=$((pass + 1)); else echo "FAIL allow: malformed JSON (rc=$rc)"; fail=$((fail + 1)); fi
run_hook "$(jq -nc '{tool_name: "Read", tool_input: {file_path: "/home/o/himmel_tmp"}}')"
if [ "$rc" = 0 ]; then echo "ok   allow: a non-Bash tool"; pass=$((pass + 1)); else echo "FAIL allow: a non-Bash tool (rc=$rc)"; fail=$((fail + 1)); fi

echo
echo "test-block-unbounded-tmp-walk: $pass passed, $fail failed"
[ "$fail" = 0 ]
