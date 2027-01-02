#!/usr/bin/env bash
# Promise: text that a command only writes down is no command; text that it may run is
# still read. Both guards get each row as a whole call.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || exit 1
SCRATCH=$(tmpdir) || exit 1
trap 'rm -rf "$SCRATCH"' EXIT
unset DESTRUCTIVE_OK READ_SECRETS_OK
FAILED=0
ROWS=0

row() {
    local want=$1 guard=$2 label=$3 cmd=$4 rc
    ROWS=$((ROWS + 1))
    if ! jq -cn --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}' >"$SCRATCH/call.json"; then
        echo "FAIL $guard: $label - the call could not be written"
        FAILED=$((FAILED + 1))
        return
    fi
    (cd "$SCRATCH" && bash "$HERE/$guard.sh" <"$SCRATCH/call.json" >/dev/null 2>"$SCRATCH/err")
    rc=$?
    if [ "$rc" = "$want" ]; then
        echo "PASS $guard: $label"
    else
        echo "FAIL $guard: $label - wanted $want, got $rc: $(head -n 1 "$SCRATCH/err")"
        FAILED=$((FAILED + 1))
    fi
}

both() {
    local want=$1 label=$2 cmd=$3
    row "$want" block-destructive-commands "$label" "${cmd//LINE/git tag -d v1}"
    row "$want" block-read-secrets "$label" "${cmd//LINE/cat ~/.netrc}"
}

both 2 'the line alone' 'LINE'

both 0 'written only' $'cat > a/note.md <<\'E\'\nLINE\nE'
both 0 'added to a file' $'cat >> a/note.md <<"E"\nLINE\nE\nls a'
both 0 'target after the block opener' $'cat <<\'E\' > note.md\nLINE\nE'
both 0 'after cd, tabs before the end word' $'cd a && cat > note.md <<-\'E\'\n\tLINE\n\tE'
both 0 'two blocks' $'cat > a.md <<\'E\'\nLINE\nE\ncat > b.txt <<\'F\'\nLINE\nF\ngit status'
both 0 'a commit text' $'cat > msg.txt <<\'E\'\nLINE\nE\ngit add a && git commit -qF msg.txt'
both 0 'a script that is only checked' $'cat > r.sh <<\'E\'\nLINE\nE\nbash -n r.sh && shellcheck r.sh'
both 0 'another script runs' $'cat > note.md <<\'E\'\nLINE\nE\nbash tools/check.sh "$PWD"'

row 0 block-destructive-commands 'a Python program that replaces text' $'python3 - <<\'E\'\ns = open("a").read().replace("git tag -d v1", "x")\nopen("a", "w").write(s)\nE'
row 0 block-destructive-commands 'a written Python program that replaces text' $'cat > ed.py <<\'E\'\ns = open("a").read().replace("git tag -d v1", "x")\nE\npython3 ed.py'
row 2 block-read-secrets 'a Python program that prints its environment' $'python3 - <<\'E\'\nprint(open("/proc/self/environ").read())\nE'

both 2 'written, then started' $'cat > r.sh <<\'E\'\nLINE\nE\nbash r.sh'
both 2 'a module started by its name' $'cat > tool.py <<\'E\'\nimport os\nos.system("LINE")\nE\npython3 -m tool'
both 2 'a module whose name stands in quotes' $'cat > tool.py <<\'E\'\nimport os\nos.system("LINE")\nE\npython3 -m "tool"'
both 2 'a module that another program loads' $'cat > tool.py <<\'E\'\nimport os\nos.system("LINE")\nE\npython3 -c "import tool"'
both 2 'a module that Node loads' $'cat > tool.js <<\'E\'\nrequire("child_process").execSync("LINE")\nE\nnode -e "require(\'./tool\')"'
both 2 'written, then started by its path' $'cat > d/r.sh <<\'E\'\nLINE\nE\nchmod +x d/r.sh && ./d/r.sh'
both 2 'written, then sourced' $'cat > r.sh <<\'E\'\nLINE\nE\n. ./r.sh'
both 2 'started by a pattern in a loop' $'cat > r.sh <<\'E\'\nLINE\nE\nfor f in *.sh; do bash "$f"; done'
both 2 'started by a pattern' $'cat > d/r.sh <<\'E\'\nLINE\nE\ncd d && ./*.sh'
both 2 'started by a name' $'F=r.sh\ncat > r.sh <<\'E\'\nLINE\nE\nbash -o pipefail $F'
both 2 'read by a shell from a name' $'cat > d/r.sh <<\'E\'\nLINE\nE\nbash < $F'
both 2 'read by a shell from a name without a blank' $'cat > d/r.sh <<\'E\'\nLINE\nE\nbash<$F'
both 2 'started by find' $'cat > d/r.sh <<\'E\'\nLINE\nE\nfind d -type f -exec bash {} +'
both 2 'started by xargs' $'cat > d/r.sh <<\'E\'\nLINE\nE\nls d/* | xargs -n1 bash'
both 2 'copied by a pattern and started' $'cat > d/r.sh <<\'E\'\nLINE\nE\ncp d/* q.sh; bash q.sh'
both 2 'its file piped into a shell' $'cat > r.sh <<\'E\'\nLINE\nE\ncat r.sh | sh'
both 2 'every file piped into a shell' $'cat > r.sh <<\'E\'\nLINE\nE\ncat * | sh'
both 2 'eval of its file' $'cat > r.sh <<\'E\'\nLINE\nE\neval "$(cat r.sh)"'
both 2 'the block piped into a shell' $'cat <<\'E\' | sh\nLINE\nE'
both 2 'the block is a shell program' $'bash <<\'E\'\nLINE\nE'
both 2 'eval of the block' $'x=$(cat <<\'E\'\nLINE\nE\n)\neval "$x"'
both 2 'the end word is not quoted' $'cat > note.md <<E\n$(LINE)\nE'
both 2 'the opener is only text in quotes' $'echo \'cat > note.md <<"E"\'\nLINE\nE'
both 2 'the opener is only a comment' $'echo hi # cat > note.md <<\'E\'\nLINE\nE'
both 2 'a line after the block' $'cat > note.md <<\'E\'\nx\nE\nLINE'

row 2 block-destructive-commands 'Git reads the file by itself' $'cat >> .git/config <<\'E\'\n[alias]\n\tu = !git reset --hard\nE'
row 2 block-destructive-commands 'Python starts the line' $'python3 - <<\'E\'\nimport subprocess\nsubprocess.run("git tag -d v1", shell=True)\nE'
row 2 block-destructive-commands 'a written Python program starts the line' $'cat > ed.py <<\'E\'\nimport os\nos.system("git tag -d v1")\nE\npython3 ed.py'
row 2 block-destructive-commands 'what Python prints goes into a shell' $'{ python3 - <<\'E\'\nprint("git tag -d v1")\nE\n} | sh'
row 2 block-destructive-commands 'Python writes a script that is started' $'python3 - <<\'E\'\nopen("r.sh", "w").write("git tag -d v1")\nE\nbash r.sh'
row 2 block-destructive-commands 'Python writes a script without an ending' $'python3 - <<\'E\'\nopen("run", "w").write("git tag -d v1")\nE\nbash run'
row 2 block-destructive-commands 'Python writes a program that is started by its path' $'python3 - <<\'E\'\nopen("run", "w").write("git tag -d v1")\nE\nchmod +x run && ./run'
row 2 block-destructive-commands 'the shell has an option of two words' $'python3 - <<\'E\'\nopen("r.sh", "w").write("git tag -d v1")\nE\nbash -o pipefail r.sh'
row 2 block-destructive-commands 'the two-word option stands in a group' $'python3 - <<\'E\'\nopen("r.sh", "w").write("git tag -d v1")\nE\nbash -euo pipefail r.sh'
both 2 'a grouped option before a name' $'F=r.sh\ncat > r.sh <<\'E\'\nLINE\nE\nbash -euo pipefail $F'
row 2 block-destructive-commands 'what Python prints goes into a script that is started' $'cat > ed.py <<\'E\'\nprint("git tag -d v1")\nE\npython3 ed.py > r.sh && bash r.sh'
row 2 block-destructive-commands 'what Python prints is added to a script that is started' $'cat > ed.py <<\'E\'\nprint("git tag -d v1")\nE\npython3 ed.py >> r.sh && bash r.sh'
row 2 block-destructive-commands 'a shell reads what Python writes, without a blank' $'python3 - <<\'E\'\nopen("run", "w").write("git tag -d v1")\nE\nbash<run'
row 2 block-destructive-commands 'a long value stands before the started program' $'python3 - <<\'E\'\nopen("run", "w").write("git tag -d v1")\nE\n'"LABEL=$(printf 'a%.0s' {1..700}) ./run"
row 2 block-destructive-commands 'a second block starts what Python writes' $'python3 - <<\'E\'\nopen("r.sh", "w").write("git tag -d v1")\nE\nbash <<\'F\'\nbash r.sh\nF'
row 2 block-destructive-commands 'a shell starts a file that ends like a Python program' $'python3 - <<\'E\'\nopen("r.py", "w").write("git tag -d v1")\nE\nbash r.py'
row 2 block-destructive-commands 'a shell sources a file that ends like a Python program' $'python3 - <<\'E\'\nopen("r.py", "w").write("git tag -d v1")\nE\n. ./r.py'
row 0 block-destructive-commands 'Python starts the file that Python wrote' $'python3 - <<\'E\'\nopen("r.py", "w").write("git tag -d v1")\nE\npython3 ./r.py'
row 2 block-destructive-commands 'mksh starts what Python writes' $'python3 - <<\'E\'\nopen("r.sh", "w").write("git tag -d v1")\nE\nmksh r.sh'
row 2 block-destructive-commands 'yash starts what Python writes' $'python3 - <<\'E\'\nopen("r.sh", "w").write("git tag -d v1")\nE\nyash r.sh'
row 2 block-destructive-commands 'posh starts what Python writes' $'python3 - <<\'E\'\nopen("r.sh", "w").write("git tag -d v1")\nE\nposh r.sh'
both 2 'mksh starts a file by a name' $'cat > d/r.sh <<\'E\'\nLINE\nE\nmksh $F'
row 0 block-destructive-commands 'another script runs after the Python program' $'cd /srv/open && python3 - <<\'E\'\ns = open("a").read().replace("git tag -d v1", "x")\nE\nbash tools/check.sh'

ROWS=$((ROWS + 1))
# shellcheck disable=SC2016 # the inner shell expands it
if "$HERE/../lib/shims/timeout" 60 bash -c '
    . "$1" || exit 1
    long=$(printf "python3 - <<\047E\047\nx = open(\"a\").read()\nE\n"; for ((i = 0; i < 3000; i++)); do echo "echo some words with a path a/b/c$i.md > d/o$i.txt"; done)
    guard_drop_text "$long" all
    [ "${#GU_NO_TEXT}" -lt "${#long}" ]' - "$HERE/lib/guard-unwrap.sh"; then
    echo "PASS a long command behind a Python program is read in time"
else
    echo "FAIL a long command behind a Python program is not read within 60 s"
    FAILED=$((FAILED + 1))
fi

if [ "$FAILED" -ne 0 ]; then
    echo "FAILED: $FAILED of $ROWS rows"
    exit 1
fi
echo "all $ROWS rows passed"
