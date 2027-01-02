#!/usr/bin/env bash
# Promise: build and cache folders that git does not track may be removed, and every other recursive delete stays refused.
# The hook only reads each command, nothing here runs one. Both copies of the hook are asked.
set -uo pipefail

repo=$(cd "$(dirname "$0")/../.." && pwd -P)
[ "$#" -gt 0 ] || set -- "$repo/scripts/hooks/block-destructive-commands.sh" \
    "$repo/marketplace/plugins/himmel-guard/hooks/block-destructive-commands.sh"

tmp=$(mktemp -d -t build-folders.XXXXXX) || exit 1
trap 'rm -rf "$tmp"' EXIT
tmp=$(cd "$tmp" && pwd -P) || exit 1
while IFS= read -r name; do unset "$name"; done < <(git rev-parse --local-env-vars)
export HOME="$tmp/home"
unset CLAUDE_PROJECT_DIR DESTRUCTIVE_OK
mkdir -p "$HOME/himmel_tmp" "$tmp/loose/node_modules" "$tmp/other-project"
g() { git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.name=t -c user.email=t@example.invalid "$@" >/dev/null 2>&1; }

new_project() {
    g init -q -b main "$1" || return 1
    echo base > "$1/app.js"
    g -C "$1" add -A && g -C "$1" commit -qm base
}
p="$tmp/my project"
mkdir -p "$p/notes" "$p/packages/web" "$p/packages/site/Build" "$p/packages/site/node_modules" "$p/htmlcov"
echo text > "$p/notes/today.md"
echo page > "$p/packages/site/Build/index.html"
echo page > "$p/htmlcov/index.html"
echo kept > "$p/packages/site/node_modules/patched.js"
printf '*.log\n/target/\n' > "$p/.gitignore"
new_project "$p" || { echo "FAIL no fixture repository"; exit 1; }
mkdir -p "$p/node_modules/a" "$p/dist" "$p/.next" "$p/target/debug" "$p/__pycache__" "$p/packages/web/node_modules" \
    "$p/packages/web/coverage" "$p/packages/web/src" "$p/coverage" "$p/packages/essay/coverage" "$p/.cache" "$p/.git/node_modules"
echo code > "$p/node_modules/a/index.js"
echo log > "$p/dist/build.log"
echo bin > "$p/target/debug/app"
echo mine > "$p/packages/essay/coverage/essay.txt"
echo new > "$p/packages/web/src/new.js"
ln -s "$tmp/other-project" "$p/out"
mkdir -p "$p/packages/lib" "$p/tmp" "$p/temp" "$p/.tmp" "$p/data"
ln -s "$tmp/other-project" "$p/packages/lib/dist"
ln -s ../../notes "$p/packages/lib/node_modules"
ln -s "$tmp/other-project" "$p/packages/link"
g init -q -b main "$p/.cache/clone" || { echo "FAIL no nested repository"; exit 1; }
g init -q --bare "$p/.turbo/store" || { echo "FAIL no bare repository"; exit 1; }
g -C "$p" worktree add -q --detach "$p/.tox/a/b/c/d" || { echo "FAIL no linked worktree"; exit 1; }
new_project "$p/packages/inner" || { echo "FAIL no inner repository"; exit 1; }
mkdir "$p/packages/inner/node_modules"
cut="$p"$'\n'
mkdir -p "$cut/node_modules" && echo kept > "$cut/node_modules/patched.js"
new_project "$cut" || { echo "FAIL no project whose name ends in a line break"; exit 1; }
ln -s "$cut" "$tmp/cut"
q="$tmp/.cache/project"
mkdir -p "$q"
new_project "$q" || { echo "FAIL no project below a cache folder"; exit 1; }
mkdir "$q/drafts" "$q/node_modules"
mkdir "$tmp/bin" "$HOME/himmel_tmp/work"
printf '%s\n' '#!/bin/sh' "cat '$tmp/mounts'" > "$tmp/bin/mount"
chmod +x "$tmp/bin/mount"

env_project() {
    mkdir -p "$1/shop/__pycache__" || return 1
    echo code > "$1/shop/cart.py"
    echo '{}' > "$1/package-lock.json"
    new_project "$1" || return 1
    mkdir -p "$1/venv/bin" "$1/.venv" "$1/node_modules"
    echo 'home = /usr/bin' > "$1/venv/pyvenv.cfg"
    echo 'home = /usr/bin' > "$1/.venv/pyvenv.cfg"
    echo bytes > "$1/shop/__pycache__/cart.cpython-313.pyc"
    echo bytes > "$1/shop/cart.pyc"
}
py="$tmp/my shop"
env_project "$py" || { echo "FAIL no Python project"; exit 1; }
mkdir -p "$py/shop/venv/__pycache__" "$py/work/venv" "$py/kept/venv" "$py/locks/yarn.lock"
echo mine > "$py/work/venv/plan.md"
echo 'home = /usr/bin' > "$py/kept/venv/pyvenv.cfg"
g -C "$py" add kept
g -C "$py" commit -qm kept || { echo "FAIL no tracked environment"; exit 1; }
ln -s "$tmp/other-project" "$py/locks/pnpm-lock.yaml"
echo 'home = /usr/bin' > "$tmp/other-project/pyvenv.cfg"
ln -s "$tmp/other-project" "$py/locks/.venv"
py_bad() {
    local d="$tmp/$1"
    env_project "$d" || { echo "FAIL no Python project $1"; exit 1; }
    shift
    (cd "$d" && "$@") || { echo "FAIL no fixture $d"; exit 1; }
}
py_bad own-text sh -c 'echo mine > shop/__pycache__/notes.txt'
py_bad link-in-cache ln -s ../../package-lock.json shop/__pycache__/cart.pyc
py_bad no-source rm shop/cart.py
py_bad branch-name git branch shop/cart.pyc
py_bad branch-folder git branch __pycache__/x
py_bad inner git init -q shop/vendor
py_bad bare git init -q --bare store
py_bad line-break sh -c 'touch "shop/cart.pyc
orphan.pyc"; echo code > orphan.py'
py_bad linked-config sh -c 'mv venv/pyvenv.cfg shop/own.cfg; ln -s ../shop/own.cfg venv/pyvenv.cfg'
py_bad tracked sh -c 'git add -f shop/cart.pyc shop/__pycache__'
wipe_cache='find . -name __pycache__ -type d -exec rm -rf {} +'
wipe_files="find . -name '*.pyc' -delete"
printf '%s\n' "mount --bind \"\$1\" \"\$2\" && exec bash \"\$3\"" > "$tmp/mounted"

cases=0 failed=0
payload() { jq -nc --arg c "$1" --arg d "$2" '{tool_name:"Bash",cwd:$d,tool_input:{command:$c,description:"clean"}}'; }
ask() {
    local want=$1 label=$2 body=$3 got=0
    shift 3
    printf '%s' "$body" | env ${1+"$@"} bash "$hook" >/dev/null 2>"$tmp/err" || got=$?
    cases=$((cases + 1))
    [ "$got" = "$want" ] && return
    failed=$((failed + 1))
    printf 'FAIL %s: want rc %s, got %s: %s\n' "${hook#"$repo"/}" "$want" "$got" "$label"
}
may() { ask 0 "may: $1" "$(payload "$1" "${2:-$p}")"; }
no() { ask 2 "refused: $1" "$(payload "$1" "${2:-$p}")"; }

for hook in "$@"; do
    may 'rm -rf node_modules'
    may 'rm -rf dist build'
    may 'rm -rf ./dist/*'
    may 'rm -rf .next coverage && npm run build'
    may 'rm -rf target/debug'
    may 'rm -r __pycache__ .pytest_cache'
    may 'rm -f debug.log'
    may 'git checkout -b feature/login'
    may 'git push origin feature/login'
    may 'docker compose up -d'
    may 'docker build -t app .'
    may 'terraform plan'

    mkdir -p "$HOME/.himmel"
    printf '{"policy":{"destructive_check":"off"}}\n' > "$HOME/.himmel/config.json"
    may 'rm -rf notes'
    for set in '{"policy":{"destructive_check":"on"}}' '{"policy":{"destructive_check":false}}' '{"policy":{"destructive_check":"off"}}{' '{"destructive_check":"off"}'; do
        printf '%s\n' "$set" > "$HOME/.himmel/config.json"
        ask 2 "refused with $set" "$(payload 'rm -rf notes' "$p")"
    done
    rm "$HOME/.himmel/config.json"

    may 'rm -rf node_modules/'
    may 'rm -rf -- dist'
    may 'rm --recursive --force target'
    may 'rm -rf dist && rm -rf node_modules && npm ci'
    may 'rm -rf packages/web/node_modules'
    may 'rm -rf node_modules coverage' "$p/packages/web"
    may 'rm -rf node_modules' "$p/packages/inner"
    may "rm -rf $q/node_modules" "$q"
    may 'rm -rf node_modules && NODE_ENV=production npm run build'
    may 'rm -rf node_modules && timeout 300 npm ci'
    may 'rm -rf node_modules dist && echo "done"'
    may "rm -rf node_modules && bash -c 'npm ci'"

    for c in 'rm -rf venv && python3 -m venv venv' 'rm -rf .venv' 'rm -rf venv/' 'rm -rf venv/bin' \
        'rm -rf node_modules package-lock.json && npm install' 'rm -f package-lock.json' \
        "$wipe_cache" 'find . -type d -name __pycache__ -exec rm -rf {} +' 'find . -type d -name "__pycache__" -exec rm -r {} \;' \
        "find . -name '__pycache__' -type d -prune -exec rm -rf '{}' + && pytest" \
        "$wipe_files" 'find . -type f -name "*.py[co]" -delete' "$wipe_files && $wipe_cache"; do
        may "$c" "$py"
    done
    may "$wipe_cache" "$py/shop"
    for c in 'rm -rf work/venv' 'rm -rf work/venv/plan.md' 'rm -rf kept/venv' 'rm -rf locks/.venv' 'rm -rf locks/yarn.lock' \
        'rm -rf locks/pnpm-lock.yaml' 'rm -rf package-lock.json shop' 'rm -rf package.json' 'rm -rf package-lock.json/' 'rm -rf .git/yarn.lock' \
        'rm -rf env' 'rm -rf ../my shop/venv' "$wipe_files && rm -rf shop" "$wipe_cache; rm -rf shop" \
        'find . -name *.pyc -delete' "find . -name '*.py' -delete" "find . -name '*.py*' -delete" "find . -delete -name '*.pyc'" \
        "find . -name '*.pyc' -o -delete" "find .. -name '*.pyc' -delete" "find / -name '*.pyc' -delete" "find -L . -name '*.pyc' -delete" \
        "find . .. -name '*.pyc' -delete" "find shop -name '*.pyc' -delete" \
        'find . -name __pycache__ -exec rm -rf {} +' 'find . -name shop -type d -exec rm -rf {} +' 'find . -name __pycache__ -type d -exec rm -rf . +' \
        'find . -name __pycache__ -type d -exec rm -rf {} shop +' 'find -L . -name __pycache__ -type d -exec rm -rf {} +'; do
        no "$c" "$py"
    done
    for c in own-text link-in-cache inner bare branch-folder tracked; do no "$wipe_cache" "$tmp/$c"; done
    for c in no-source branch-name inner bare tracked; do no "$wipe_files" "$tmp/$c"; done
    may 'rm -rf shop/venv/__pycache__' "$py"
    no "$wipe_files" "$tmp/line-break"
    no 'rm -rf venv' "$tmp/linked-config"
    no "find . -name \"__pycache__ -type d -exec rm -rf {} + && #\" -o -name cart.py -delete" "$py"
    no "find . -name '__pycache__ -type d -exec rm -rf {} + && #' -o -name cart.py -delete" "$py"
    no "find . -name __pycache__' -type d -exec rm -rf {} + && #' -o -name cart.py -delete" "$py"
    no "$wipe_cache" "$tmp/loose"
    no "$wipe_files" "$tmp/loose"

    for c in 'rm -rf ~' 'rm -rf /' 'rm -rf /*' 'rm -rf .' 'rm -rf ./' 'rm -rf ./*' 'rm -rf *' 'rm -rf ..' 'rm -rf .git' \
        'rm -rf ../other-project' 'rm -rf out/' 'rm -rf out/*' 'rm -rf notes' 'rm -rf packages/web/src' \
        'rm -rf node_modules ../other-project' 'rm -rf node_modules notes' "rm -rf \"\$BUILD_DIR\"" "rm -rf \$BUILD_DIR/dist" \
        'git push --force origin main' 'git reset --hard HEAD~3' 'git clean -fdx' 'find . -delete' 'find dist -delete'; do
        no "$c"
    done
    for c in 'rm -rf tmp' 'rm -rf temp' 'rm -rf .tmp' 'rm -rf data' \
        'rm -rf packages/lib/dist' 'rm -rf packages/lib/dist/' 'rm -rf packages/lib/dist/*' 'rm -rf packages/lib/dist/build' \
        'rm -rf packages/lib/node_modules/*' 'rm -rf packages/lib/node_modules/today.md' 'rm -rf packages/site/node_modules' 'rm -rf packages/link/node_modules' \
        'rm -rf packages/site/build' 'rm -rf packages/site/Build' 'rm -rf packages/SITE/build/' 'rm -rf htmlcov' 'rm -rf packages/essay/coverage' 'rm -rf packages/essay/coverage/*' \
        'rm -rf packages/essay/coverage/essay.txt' \
        'rm -rf .cache' 'rm -rf .cache/clone' 'rm -rf .turbo' 'rm -rf .turbo/store' 'rm -rf .tox' 'rm -rf .tox/a/b/c/d' \
        'rm -rf packages/inner/node_modules' 'rm -rf .git/node_modules' 'rm -rf .GIT/node_modules' 'rm -rf node_modules/.git'; do
        no "$c"
    done
    for c in 'rm -rf node_modules/..' 'rm -rf dist/../notes' 'rm -rf ../node_modules' 'rm -rf node_modules//' 'rm -rf .//node_modules' \
        'rm -rf ./././node_modules' 'rm -rf .//*' 'rm -rf //*' 'rm -rf node_modules*' 'rm -rf */node_modules' 'rm -rf node_modules/*/x' \
        'rm -rf node_modules/.*' 'rm -rf {node_modules,notes}' 'rm -rf ~/node_modules' 'rm -rf "node_modules"' 'rm -rf node_module\s' \
        "rm -rf \$(echo node_modules)" "rm -rf node_modules \$X" 'rm -rf -- -rf' 'rm -rf --no-preserve-root node_modules' \
        "rm -rf $tmp/other-project/dist" "rm -rf $tmp/loose/node_modules"; do
        no "$c"
    done
    for c in 'rm -rf node_modules && X=1 rm -rf notes' 'rm -rf node_modules && timeout 300 rm -rf notes' \
        'rm -rf node_modules && "rm" -rf notes' 'rm -rf node_modules && X=1 rm -rf dist' 'rm -rf node_modules && rm -rf notes' 'rm -rf node_modules && rm -rf ~' 'rm -rf node_modules; rm -rf notes' \
        'rm -rf node_modules || rm -rf notes' 'rm -rf node_modules & rm -rf notes' 'rm -rf node_modules &&& rm -rf notes' \
        $'rm -rf node_modules\nrm -rf notes' $'rm -rf node_modules &&\nrm -rf notes' $'rm -rf node_modules \\\n notes' \
        'rm -rf node_modules && git clean -fdx' 'cd notes && rm -rf node_modules' 'cd .. && rm -rf dist' \
        'rm -rf dist && cd .. && rm -rf dist' 'rm -rf dist && ln -s ~ dist && rm -rf dist/*' "bash -c 'rm -rf dist'" \
        'rm -rf dist && bash -c "rm -rf notes"' 'sudo rm -rf dist' 'rm() { command rm -rf ~; }; rm -rf dist' 'rm -rf dist > notes/today.md'; do
        no "$c"
    done
    many='rm -rf'
    for c in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17; do many="$many dist/$c"; done
    no "$many"
    no "rm -rf $q/drafts" "$q"
    no 'rm -rf drafts' "$q"
    no "rm -rf $q" "$q"
    no 'rm -rf node_modules' "$cut"
    no 'rm -rf node_modules' "$tmp/cut"
    no 'rm -rf node_modules' "$tmp/loose"
    no 'rm -rf node_modules' "$tmp/gone"
    no 'rm -rf node_modules' 'my project'
    no 'rm -rf notes' "$p/node_modules"
    no 'rm -rf dist' "$p/.git"
    no 'rm -rf x' "$p/.cache/clone"

    line='rm -rf node_modules' kept='rm -rf packages/site/node_modules'
    ask 2 "no folder named: $line" "$(jq -nc --arg c "$line" '{tool_name:"Bash",tool_input:{command:$c}}')"
    ask 2 "another start folder: $line" "$(jq -nc --arg c "$line" --arg d "$p" '{tool_name:"Bash",cwd:$d,tool_input:{command:$c,workdir:"/"}}')"
    ask 2 "two requests: $line" "$(payload 'ls' "$p")$(payload "$line" "$p")"
    ask 2 "the home folder is the project: $line" "$(payload "$line" "$p")" HOME="$p"
    ask 2 "the home folder is in the project: $line" "$(payload "$line" "$p")" HOME="$p/notes"
    ask 2 "no home folder: $line" "$(payload "$line" "$p")" HOME=
    ask 2 "git is pointed elsewhere: $kept" "$(payload "$kept" "$p")" GIT_DIR="$p/packages/inner/.git" GIT_WORK_TREE="$p"
    ask 2 "another index: $kept" "$(payload "$kept" "$p")" GIT_INDEX_FILE="$tmp/none"
    no "rm -rf node_modules && rm -rf $HOME/himmel_tmp/work"
    no "bash -c 'rm -rf $HOME/himmel_tmp/work'"
    no "echo ok && bash -c 'rm -rf $HOME/himmel_tmp/work'"
    no "rm -rf node_modules && bash -c 'rm -rf ~/himmel_tmp/work'"
    fake="PATH=$tmp/bin:$PATH"
    ask 2 "the mount list cannot be read: $line" "$(payload "$line" "$p")" "$fake"
    printf '/dev/d1 on %s (apfs, local)\n' / "$p" "$tmp/node_modules" > "$tmp/mounts"
    ask 0 "the project is a mounted disk: $line" "$(payload "$line" "$p")" "$fake"
    printf '/dev/d2 on %s (apfs, local)\n' "$p/packages/Web/Node_modules/a" > "$tmp/mounts"
    for c in packages/web/node_modules packages/web/node_modules/a packages/web/node_modules/a/b; do
        ask 2 "a disk mounted under another spelling: rm -rf $c" "$(payload "rm -rf $c" "$p")" "$fake"
    done
    printf '/dev/d2 on %s (apfs, local)\n' "$py/shop/Cache" > "$tmp/mounts"
    for c in "$wipe_cache" "$wipe_files"; do
        ask 2 "a disk mounted below the start folder: $c" "$(payload "$c" "$py")" "$fake"
    done
    rm "$tmp/mounts"
    if unshare -rm mount --bind "$tmp/other-project" "$tmp/loose" 2>/dev/null; then
        for c in node_modules node_modules/a node_modules/a/b; do
            got=0
            payload "rm -rf $c" "$p" | unshare -rm bash "$tmp/mounted" "$tmp/other-project" "$p/node_modules/a" "$hook" >/dev/null 2>&1 || got=$?
            cases=$((cases + 1))
            [ "$got" = 2 ] || { failed=$((failed + 1)); echo "FAIL ${hook#"$repo"/}: want rc 2, got $got: refused: rm -rf $c with a mounted folder in it"; }
        done
    else
        echo "SKIP a mounted folder: this system lets the test mount nothing"
    fi
done

echo "test-block-destructive-build-folders: $((cases - failed)) passed, $failed failed"
[ "$failed" -eq 0 ]
