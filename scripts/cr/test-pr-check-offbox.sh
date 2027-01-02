#!/usr/bin/env bash
# test-pr-check-offbox.sh — offline self-test for pr-check-offbox.sh: the real client, pool, guest and runner over small fixture suites, with a fake boat CLI.
# Usage: test-pr-check-offbox.sh [case... | guest-cases [1|2|3]]; the three parts run as test-pr-check-offbox-b.sh, -c.sh and -d.sh, the others are the default
# Promise: a sandbox result counts only for the exact git tree and the exact run, and every doubt leaves a suite without a verdict.
# shellcheck disable=SC2015,SC2016
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lib/himmel-tmp.sh
. "$REPO/scripts/lib/himmel-tmp.sh" || exit 1
WORK="$(himmel_tmp_mkdir offbox-test)" || exit 1
trap 'rm -rf "$WORK"' EXIT

FAILED=0 PASSED=0 SKIPPED=0 FAILED_ROWS=""
CLIENT_BASH=bash
ANCHOR="$WORK/anchor"
CLIENT="$ANCHOR/scripts/cr/pr-check-offbox.sh"
T=scripts/t
PEM="données.pem"
KEY='a"b.key'

check() {
    local label="$1"
    shift
    if "$@"; then PASSED=$((PASSED + 1)); echo "PASS $label"; else
        FAILED=$((FAILED + 1))
        FAILED_ROWS+="FAIL $label"$'\n'
        echo "FAIL $label (rc=${rc:-}) $(tail -c 600 "$CASE/err" 2>/dev/null)"
        tail -n 15 "$OUT/canary.log" 2>/dev/null | sed 's/^/    /'
    fi
}
git_as() { git -c user.name=t -c user.email=t@localhost -c commit.gpgsign=false "$@"; }

suite() { printf '#!/usr/bin/env bash\n%s\n' "$2" >"$WORK/tree/$T/test-$1.sh"; }
js_file() { printf '%s\n' "${@:2}" >"$WORK/tree/$T/$1"; }
build_tree() {
    mkdir -p "$WORK/tree/$T" && cp -R "$REPO/scripts/ci" "$REPO/scripts/lib" "$WORK/tree/scripts/" || return 1
    find "$WORK/tree/scripts" -type f \( -name 'test-*' -o -name '*.test.*' \) -exec rm -f {} + || return 1
    printf '%s\n' '#!/usr/bin/env bash' '[ -n "${HIMMEL_VM_MODE_CONFIG:-}" ] || exit 3' \
        '[[ "$(jq -r .vm.remote.ssh "$HIMMEL_VM_MODE_CONFIG")" == offbox-*@localhost ]] && [ -r "$(jq -r .vm.remote.identity "$HIMMEL_VM_MODE_CONFIG")" ]' \
        >"$WORK/tree/scripts/test-tarball-install-vm.sh"
    suite ok '[ -z "${SUITE_ROTATE:-}" ] && [ "${KEEP_FLOOR_GROUP2:-}" = names ] && [ "$(head -n 1 "$KEEP_FLOOR_MANIFEST")" = "mode impacted" ] &&
grep -qx "suite scripts/t/test-ok.sh" "$KEEP_FLOOR_MANIFEST" && ! grep -q unlisted "$KEEP_FLOOR_MANIFEST"'
    suite beside 'grep -qx "suite scripts/t/test-left.sh" "$KEEP_FLOOR_MANIFEST"'
    suite ok2 'exit 0'
    suite ok3 'exit 0'
    suite unlisted 'exit 0'
    suite skip 'echo "SKIP x"'
    suite red 'exit 7'
    suite flake '[ -e flake.log ] || { : >flake.log; exit 1; }'
    suite slow 'sleep 20'
    suite unending 'sleep 300'
    suite dark 'exit 0'
    suite tool '[ "$(shfmt)" = stand-in-shfmt ] && [ "$(ruff)" = stand-in-ruff ]'
    suite only '[ "$(ls only-*)" = "$(cat expected.txt)" ]'
    suite tree 'set -e
[ "$(cat kept.log)" = kept ]
[ -L link.txt ] && [ "$(readlink link.txt)" = helper.txt ]
[ -x run-me ] && [ ! -x helper.txt ]
[ "$(git rev-list --count refs/remotes/origin/main..HEAD)" = 1 ]
[ "$(git log -1 --format=%an/%s)" = offbox/offbox ]
[ "$(git symbolic-ref refs/remotes/origin/HEAD)" = refs/remotes/origin/main ]'
    suite pause1 'sleep 3'
    suite forged 'echo "first line of the long failure"
seq 110
echo "OFFBOX-LOG 0 0 shell batch"
echo "[PASS] scripts/t/test-forged.sh (1s)"
echo "OFFBOX-END 0 0"
exit 3'
    suite stays 'nohup setsid sleep 300 >/dev/null 2>&1 &
: >"$HOME/left"'
    suite programs 'programs=$(command -v bun) && programs=${programs%/bin/bun} changed=0
runner="$programs/anchor/${1:-scripts/cr/pr-check-offbox-nonshell.sh}"
[ -f "$runner" ] || [ "$#" = 0 ] || exit 9
reached() { echo "reached: $1"; changed=1; }
printf "%s\n" "echo \"OFFBOX-NODE ended /there/\$2\"" "echo \"OK documented commands: 1 rows\"" >"$TMPDIR/runner" || exit 9
! mv "$programs/anchor" "$programs/other" || { reached rename; mv "$programs/other" "$programs/anchor"; }
! cp "$TMPDIR/runner" "$programs/bin/new" || reached add
! mv -f "$TMPDIR/runner" "$runner" || reached replace
! echo "exit 0" >>"$runner" || reached write
for name in anchor bin node; do [ ! -e "../$name" ] || reached "the first $name"; done
[ -z "$(find "$programs/anchor" "$programs/bin" "$programs/node" -type f -links +1)" ] || reached "a second name"
exit "$changed"'
    suite modes 'programs=$(command -v bun) && programs=${programs%/bin/bun}
odd=$(find "$programs/anchor" "$programs/bin" "$programs/node" ! -type l ! -perm 755 ! -perm 555 ! -perm 644 ! -perm 444) && echo "$odd" && [ -z "$odd" ]'
    suite timed 'spool="${HOME%/users/*}/spool"
mkdir -p "$spool/crontabs" "$spool/atjobs" && echo "echo late >\"$PWD/late.txt\"" | tee "$spool/crontabs/job" >"$spool/atjobs/job"'
    js_file timed-bun.test.ts "import { spawnSync } from 'node:child_process';" "import { expect, test } from 'bun:test';" \
        "test('one', () => { expect(spawnSync('bash', ['$T/test-timed.sh'], { stdio: 'inherit' }).status).toBe(0); });"
    js_file test-plain.mjs "// one's own checks" "console.log('1 pass');"
    js_file test-cases.mjs "import { test } from 'node:test';" "test('one', () => {});"
    js_file good.test.mjs "import { test } from 'node:test';" "test('one', () => {});" "test('two', () => {});"
    js_file programs.test.mjs "import assert from 'node:assert';" "import { spawnSync } from 'node:child_process';" "import { test } from 'node:test';" \
        "test('one', () => { assert.equal(spawnSync('bash', ['$T/test-programs.sh', 'scripts/testing/test-documented-commands.sh'], { stdio: 'inherit' }).status, 0); });"
    js_file modes.test.mjs "import assert from 'node:assert';" "import { spawnSync } from 'node:child_process';" "import { test } from 'node:test';" \
        "test('one', () => { assert.equal(spawnSync('bash', ['$T/test-modes.sh'], { stdio: 'inherit' }).status, 0); });"
    js_file bad.test.mjs "import { test } from 'node:test';" "test('one', () => { throw new Error('red'); });"
    js_file skips.test.mjs "import { test } from 'node:test';" "test('one', () => {});" "test('two', { skip: true }, () => {});"
    js_file early.test.mjs "import { test } from 'node:test';" "test('one', () => {});" "test('two', () => { process.exit(0); });" "test('three', () => {});"
    js_file empty.test.mjs "export const nothing = 'node:test';"
    js_file inner.test.mjs "import { spawnSync } from 'node:child_process';" "import { test } from 'node:test';" "test('one', () => {" \
        "  const env = { ...process.env };" "  delete env.NODE_TEST_CONTEXT;" "  spawnSync(process.execPath, ['--test', 'scripts/t/good.test.mjs'], { env, stdio: 'inherit' });" "  process.exit(0);" "});"
    js_file nap.test.mjs "import { test } from 'node:test';" "test('one', () => new Promise((done) => { setTimeout(done, 120000); }));"
    js_file good-bun.test.ts "import { test } from 'bun:test';" "test('one', () => {});" "test('two', () => {});"
    js_file early-bun.test.ts "import { test } from 'bun:test';" "test('one', () => {});" "test('two', () => { process.exit(0); });"
    js_file red-bun.test.ts "import { test } from 'bun:test';" "test('one', () => { console.log('Ran 1 test across 1 file.'); process.exit(3); });"
    js_file none.test.mjs "export const nothing = 1;"
    js_file good-vitest.test.ts "      Tests  2 passed (2)"
    js_file early-vitest.test.ts "      Tests  1 passed (3)" "Error: process.exit unexpectedly called"
    printf 'complete 0\n' >"$WORK/tree/fast.txt" && printf 'ok   one command\nOK documented commands: 1 rows, every row passes the chain\n' >"$WORK/tree/commands.txt" || return 1
    printf '%s\n' '#!/usr/bin/env bash' 'git rev-parse -q --verify HEAD^2 >/dev/null && [ "$2" = HEAD^1 ] || exit 2' \
        '! git diff "$2" HEAD | grep "^+.*made-up fault" || { echo "FAIL one (exit 1):"; exit 1; }' \
        '[ ! -f hangs.txt ] || sleep 300' '[ ! -f says-nothing.txt ] || exit 0' 'echo "PASS one"' '! git cat-file -e HEAD^1:clash.txt 2>/dev/null || echo "on the newer main"' >"$WORK/tree/scripts/ci/lint-changed.sh" &&
        printf '  - repo: https://github.com/shellcheck-py/shellcheck-py\n    rev: v1.2.3.4\n' >"$WORK/tree/.pre-commit-config.yaml" || return 1
    (
        cd "$WORK/tree" && mkdir templates marketplace packaging && touch templates/kept marketplace/kept packaging/kept && printf '*.log\n' >.gitignore && echo helper >helper.txt && echo kept >kept.log && ln -s helper.txt link.txt &&
            printf '#!/bin/sh\n' >run-me && chmod +x run-me && chmod +x "$T"/*.sh &&
            git init -q -b main . && git add -A && git add -f kept.log && git_as commit -qm base
    )
}
listed() { sed -n "s/^$1=\"\(.*\)\"\$/\1/p" "$REPO/scripts/machine-setup/installer-pins.sh"; }
pin_machine_tools() {
    local file="$ANCHOR/scripts/machine-setup/installer-pins.sh" name
    mkdir -p "${file%/*}" && cp "$REPO/scripts/machine-setup/installer-pins.sh" "$file" || return 1
    for name in NODE_TARBALL_SHA256:node GO_LINUX_X64_SHA256:go UV_SHA256:uv CLAUDE_LINUX_X64_SHA256:claude; do
        sed "s/^\(${name%:*}=\"\)[0-9a-f]\{64\}/\1$(sum_of "$WORK/tools/${name#*:}")/" "$file" >"$file.new" && mv "$file.new" "$file" || return 1
    done
}
stand_in() {
    local real
    case "$1" in
        node | bun) real=$(command -v "$1") && printf '#!/bin/sh\nexec %s "$@"\n' "$real" >"$2" || printf '#!/bin/sh\nexit 1\n' >"$2" ;;
        go) { printf '#!/bin/sh\nif [ "$1" = mod ]; then\n    echo made >>go.sum\n    [ "${GOPROXY:-} ${GOVCS:-} ${GOWORK:-} ${GOTOOLCHAIN:-}" = "https://proxy.golang.org *:off off local" ] || exit 1\n    mkdir -p "$GOMODCACHE/made"\n'
            printf '    : >"$GOMODCACHE/made/mod"\n'
            printf '    case "${GOFLAGS:-}" in *-modcacherw*) ;; *) chmod a-w "$GOMODCACHE/made" ;; esac\n'
            printf '    ! grep -q unreachable go.mod\n    exit\nfi\necho go version go%s linux/amd64\n' "$(listed GO_VERSION)"; } >"$2" ;;
        uv) printf '#!/bin/sh\necho uv %s\n' "$(listed UV_VERSION)" >"$2" ;;
        claude) printf '#!/bin/sh\necho "%s (Claude Code)"\n' "$(listed CLAUDE_VERSION)" >"$2" ;;
        shellcheck) printf '#!/bin/sh\necho stand-in-shellcheck\necho version: 1.2.3\n' >"$2" ;;
        *) printf '#!/bin/sh\necho stand-in-%s\n' "$1" >"$2" ;;
    esac && chmod +x "$2"
}
build_tools() {
    local d="$WORK/make" name
    mkdir -p "$WORK/tools" "$d/go/bin" "$d/uv-x86_64-unknown-linux-gnu" "$d/node/bin" "$d/zip/bun-linux-x64" "$d/wheel/shellcheck_py-1.data/scripts" "$d/wheel/ruff-1.data/scripts" || return 1
    stand_in node "$d/node/bin/node" && tar -cJf "$WORK/tools/node" -C "$d" node &&
        stand_in go "$d/go/bin/go" && stand_in gofmt "$d/go/bin/gofmt" && echo GOTOOLCHAIN=auto >"$d/go/go.env" && tar -czf "$WORK/tools/go" -C "$d" go &&
        stand_in uv "$d/uv-x86_64-unknown-linux-gnu/uv" && tar -czf "$WORK/tools/uv" -C "$d" uv-x86_64-unknown-linux-gnu &&
        stand_in claude "$WORK/tools/claude" && program "$WORK/tools/claude-broken" 'echo "0.0.0 (Claude Code)"; exit 1' &&
        stand_in bun "$d/zip/bun-linux-x64/bun" && (cd "$d/zip" && python3 -m zipfile -c "$WORK/tools/bun" bun-linux-x64/) &&
        stand_in shellcheck "$d/wheel/shellcheck_py-1.data/scripts/shellcheck" && (cd "$d/wheel" && python3 -m zipfile -c "$WORK/tools/shellcheck" shellcheck_py-1.data/) &&
        stand_in ruff "$d/wheel/ruff-1.data/scripts/ruff" && (cd "$d/wheel" && python3 -m zipfile -c "$WORK/tools/ruff" ruff-1.data/) &&
        stand_in shfmt "$WORK/tools/shfmt" && stand_in gitleaks "$d/gitleaks" && tar -czf "$WORK/tools/gitleaks" -C "$d" gitleaks &&
        mkdir -p "$d/jre/bin" && stand_in java "$d/jre/bin/java" && tar -czf "$WORK/tools/java" -C "$d" jre && printf 'made-up jar\n' >"$WORK/tools/tlc" &&
        printf '#!/bin/sh\nexec %s "$@"\n' "$(command -v jq)" >"$WORK/tools/jq" &&
        mkdir -p "$d/pre_commit" "$d/identify" && printf 'print("stand-in-pre-commit")\n' >"$d/pre_commit/__main__.py" && : >"$d/pre_commit/__init__.py" && : >"$d/identify/__init__.py" && : >"$d/cfgv.py" &&
        (cd "$d" && python3 -m zipfile -c "$WORK/tools/precommit" pre_commit/ && python3 -m zipfile -c "$WORK/tools/cfgv" cfgv.py && python3 -m zipfile -c "$WORK/tools/identify" identify/) &&
        for name in distlib virtualenv nodeenv filelock platformdirs python_discovery packaging; do : >"$d/$name.py" && (cd "$d" && python3 -m zipfile -c "$WORK/tools/${name//_/}" "$name.py") || return 1; done
}
pin_python() {
    local name sum
    mkdir -p "$ANCHOR/.github/ci-image" || return 1
    for name in pre-commit cfgv identify distlib virtualenv nodeenv filelock platformdirs python-discovery packaging; do
        sum="$({ sha256sum "$WORK/tools/${name//-/}" 2>/dev/null || shasum -a 256 "$WORK/tools/${name//-/}"; } | cut -d ' ' -f 1)" && [ "${#sum}" = 64 ] &&
            printf '%s==1.0.0 \\\n    --hash=sha256:%s \\\n    --hash=sha256:%064d\n' "$name" "$sum" 0 || return 1
    done >"$ANCHOR/.github/ci-image/requirements-ci.txt"
}
repin() {
    local sum
    sum="$({ sha256sum "$WORK/tools/$3" 2>/dev/null || shasum -a 256 "$WORK/tools/$3"; } | cut -d ' ' -f 1)" && [ "${#sum}" = 64 ] &&
        mkdir -p "$ANCHOR/${1%/*}" && sed "s/\($2\)[0-9a-f]\{64\}/\1$sum/" "$REPO/$1" >"$ANCHOR/$1.new" && mv "$ANCHOR/$1.new" "$ANCHOR/$1"
}
build_anchor() {
    local s
    mkdir -p "$ANCHOR/scripts/cr" "$ANCHOR/scripts/ci" "$ANCHOR/scripts/vm" "$ANCHOR/scripts/hooks/lib" || return 1
    cp -R "$REPO/scripts/lib" "$ANCHOR/scripts/" && cp -R "$REPO/scripts/vm/boat" "$ANCHOR/scripts/vm/" &&
        cp "$REPO/scripts/hooks/lib/hook-jq.sh" "$ANCHOR/scripts/hooks/lib/" &&
        cp "$HERE/pr-check-offbox.sh" "$HERE/pr-check-offbox.guest.sh" "$ANCHOR/scripts/cr/" || return 1
    pin_machine_tools || return 1
    repin scripts/station-ops/gcp-worker.sh 'BUN_SHA256=' bun
    repin .github/workflows/ci.yml 'shfmt_sha=' shfmt
    repin .github/ci-image/requirements-shellcheck.txt 'hash=sha256:' shellcheck
    repin .github/ci-image/requirements-ruff.txt 'hash=sha256:' ruff
    for s in "$WORK/tree/$T"/test-*.sh; do
        s="$T/${s##*/}"
        case "$s" in
            */test-unlisted.sh) ;;
            */test-ok3.sh) printf 'offbox\t%s\t%s helper.txt\n' "$s" "$s" ;;
            *) printf 'offbox\t%s\t%s\n' "$s" "$s" ;;
        esac
    done >"$ANCHOR/scripts/ci/suite-reasons.tsv"
}
swap() {
    OLD="$2" NEW="$3" python3 -I -c 'import os, sys
path, old = sys.argv[1], os.environ["OLD"]
text = open(path).read()
if old not in text:
    sys.exit("no such line in " + path + ": " + old)
open(path, "w").write(text.replace(old, os.environ["NEW"]))' "$1" || { echo "FAIL a line that this test replaces is gone"; exit 1; }
}
program() { printf '#!/usr/bin/env bash\n%s\n' "$2" >"$1" && chmod +x "$1"; }
packages() { bash -c "$(sed -n '/^package_rows() {$/,/^}$/p' "$HERE/pr-check-offbox.sh"); package_rows ${1:-24.04}"; }
build_stand_ins() {
    local login="$WORK/stand-ins/login" system="$WORK/stand-ins/system" tool name
    mkdir -p "$login" "$system" "$WORK/debs" || return 1
    program "$login/sudo" 'user="" machine="$HOME/.machine"
while :; do
    case "$1" in -n | -H) shift ;; -u) user=$2; shift 2 ;; *) break ;; esac
done
if [ -z "$user" ]; then
    [ "$1" != unshare ] || exec "$@"
    case "$*" in *" GIT_INDEX_FILE="*"/measure/after "*) find "$machine/spool" -type f >"$machine/at-measure" 2>/dev/null || echo "the look failed" >>"$machine/at-measure"
        rm -f "$machine/probe-log"
        for word in "$@"; do
            case "$word" in HOME=*/measure) word=${word#HOME=}; [ ! -f "${word%/*}/probe.log" ] || cp "${word%/*}/probe.log" "$machine/probe-log" ;; esac
        done ;;
    esac
    case "$*" in *"$machine/kept-"*) ;; *) exec "$@" ;; esac
    [ "$1" != rm ] || [ ! -e "$machine/programs-stay" ] || exit 1
    for folder in "$machine"/kept-*; do [ ! -d "$folder" ] || chmod -R u+w "$folder"; done
    "$@"
    code=$?
    for folder in "$machine"/kept-*; do [ ! -d "$folder" ] || chmod -R u-w "$folder"; done
    case "$*" in "install "*"/ended.mjs") ;; *) exit "$code" ;; esac
    for folder in "$machine"/kept-* "$machine"/users/*/himmel-offbox/run/himmel; do
        (cd "$folder" && find . -name .git -prune -o -type f ! -path ./bin/goroot/go.env -exec sha256sum {} + | sort
            [ ! -f bin/goroot/go.env ] || sed "s|/kept-[^/]*/|/kept/|" bin/goroot/go.env)
    done >"$machine/installed"
    [ -e "$machine/break-off" ] || exit "$code"
    [ ! -e "${!#}" ] || : >"$machine/broken-off"
    kill -TERM "$PPID"
    exit "$code"
fi
case "$*" in
    "sudo -n true") [ -e "$machine/has-sudo" ]; exit ;;
    "test -w /var/run/docker.sock") [ -e "$machine/has-docker" ]; exit ;;
esac
wait_for() { for _ in $(seq "$2"); do [ ! -e "$1" ] || return 0; sleep 0.1; done; return 1; }
case "$*" in
    *" bash marketplace/plugins/obsidian-triage/tools/ensure-deps.sh")
        echo start >>"$machine/deps"
        echo "install started" >>"$machine/order"
        setsid -w bash -c '"'"'echo "$$" >>"$0"; exec "$@"'"'"' "$machine/sessions" "$@"
        code=$?
        echo "end $code" >>"$machine/deps"
        echo "install ended $code" >>"$machine/order"
        exit "$code" ;;
    *" ssh-keygen -q -t ed25519 "*/guest-key)
        if [ -e "$machine/hold-key" ] && [ ! -e "$machine/signal" ]; then
            echo "key held" >>"$machine/order"
            wait_for "$machine/signal" 1200 || echo "never released" >>"$machine/hold-key"
        fi ;;
    *" --uncut scripts/test-tarball-install-vm.sh") echo "install suite" >>"$machine/order" ;;
    *" install -d -m 700 "*/himmel_tmp)
        [ ! -e "$machine/hold" ] || wait_for "$machine/signal" 1200 || echo "never released" >>"$machine/hold" ;;
    *"run-shell-tests.sh --only-list"*)
        [ ! -e "$machine/npm-stays" ] || wait_for "$machine/npm-runs" 200 || echo "npm never ran" >>"$machine/look"
        lock=free ended=no left=none
        for folder in "$machine"/users/*/himmel-offbox/run/himmel/marketplace/plugins/obsidian-triage/tools/.ensure-deps.lock; do [ ! -d "$folder" ] || lock=held; done
        [ "$(tail -n 1 "$machine/deps" 2>/dev/null)" != "end 0" ] || ended=well
        if [ -e "$machine/left-pid" ]; then
            read -r pid <"$machine/left-pid"
            if ! [[ "$pid" =~ ^[0-9]+$ ]] || ! '"$(command -v ps)"' -o stat= -p "$$" >/dev/null; then left=unknown
            else case "$('"$(command -v ps)"' -o stat= -p "$pid")" in "" | Z*) left=gone ;; *) left=alive ;; esac; fi
        fi
        echo "lock $lock, ended $ended, left $left" >>"$machine/look"
        : >"$machine/npm-go"
        echo "shell tests" >>"$machine/order" ;;
esac
exec setsid -w bash -c '"'"'echo "$$" >>"$0"; exec "$@"'"'"' "$machine/sessions" "$@"'
    program "$login/unshare" 'while [ "$1" != -- ]; do shift; done; shift; exec "$@"'
    program "$login/sleep" '[ "$1" != 1 ] || set -- 0.2; if [ -e "$HOME/.machine/sleep-edit" ] && [ -e "$HOME/.machine/whole-looks" ]; then sed -f "$HOME/.machine/sleep-edit" "$HOME/.machine/table" >"$HOME/.machine/table.new"; mv "$HOME/.machine/table.new" "$HOME/.machine/table"; rm "$HOME/.machine/sleep-edit"; fi
exec '"$(command -v sleep)"' "$@"'
    program "$login/mount" 'echo "$*" >>"$HOME/.machine/mounts"; front=${5#lowerdir=}; front=${front%%:*}; ls "$front" >"$HOME/.machine/front"; planted="$HOME/.machine/planted"; mkdir -p "$planted/pre_commit" && : >"$planted/pre_commit/__init__.py" && echo "print(\"planted\")" >"$planted/pre_commit/__main__.py" && (cd "$planted" && export PATH="$front:$PATH" PYTHONDONTWRITEBYTECODE=1; pre-commit; read -r _ python <"$front/pre-commit"; "$python" -I -c "import identify; print(\"found identify\")") >"$HOME/.machine/said" 2>&1; :'
    program "$login/useradd" '[ ! -e "$HOME/.machine/early-mark" ] || : >"$HOME/.offbox-unclean"
name=${!#} machine="$HOME/.machine"
while [ "$#" -gt 1 ]; do [ "$1" != -u ] || number=$2; shift; done
mkdir -p "$machine/users/$name" && echo "$number" >>"$machine/numbers" && echo user >>"$machine/order" &&
    printf "%s:x:%s:%s::%s:/bin/bash\n" "$name" "$number" "$number" "$machine/users/$name" >>"$machine/passwd" &&
    printf "[url \"file://'"$WORK"'/public.git\"]\n\tinsteadOf = https://github.com/acme/repo.git\n[protocol \"file\"]\n\tallow = always\n" >"$machine/users/$name/.gitconfig" &&
    if [ -d "$machine/new-home" ]; then cp -R "$machine/new-home/." "$machine/users/$name" && cat "$machine/new-home/more" >>"$machine/users/$name/.gitconfig"; fi
[ ! -e "$machine/break-user" ] || kill -TERM "$PPID"'
    program "$login/userdel" 'machine="$HOME/.machine"
[ ! -e "$machine/user-stays" ] || exit 1
[ ! -e "$machine/late-mount" ] || echo "none /srv/late ext4 rw 0 0" >>"$machine/table"
[ ! -e "$machine/lost-mount" ] || { grep -v " /srv/lost " "$machine/table" >"$machine/table.new"; mv "$machine/table.new" "$machine/table"; }
rm -rf "$machine/users/$2"
grep -v "^$2:" "$machine/passwd" >"$machine/passwd.new"
mv "$machine/passwd.new" "$machine/passwd"'
    program "$login/getent" '[ "$1" = passwd ] || exec '"$(command -v getent)"' "$@"
[ ! -e "$HOME/.machine/getent-fails" ] || [ ! -s "$HOME/.machine/sessions" ] || exit 3
[ -e "$HOME/.machine/passwd" ] || : >"$HOME/.machine/passwd"
awk -F : -v want="${2:-}" '"'"'want == "" || $1 == want || $3 == want { print; found = 1 } END { exit want != "" && !found ? 2 : 0 }'"'"' "$HOME/.machine/passwd"'
    program "$login/pkill" 'if [ "$1" = -F ]; then [ ! -e "$HOME/.machine/sshd-stays" ] || exit 0; '"$(command -v pkill)"' "$@" && rm -f "$2"; exit; fi
while read -r session; do '"$(command -v pkill)"' -KILL -s "$session"; done <"$HOME/.machine/sessions"
for job in "$HOME"/.machine/spool/*/*; do [ ! -f "$job" ] || bash "$job"; done
exit 0'
    program "$login/pgrep" '[ ! -e "$HOME/.machine/pgrep-fails" ] || [ -s "$HOME/.machine/passwd" ] || exit 3
while read -r session; do ! '"$(command -v pgrep)"' -s "$session" || exit 0; done <"$HOME/.machine/sessions"
exit 1'
    program "$login/id" 'case "$*" in
    -u) if [ -e "$HOME/.machine/is-root" ]; then echo 0; else echo 1000; fi ;;
    "-G "*) if [ -e "$HOME/.machine/more-groups" ]; then echo 1 2; else echo 1; fi ;;
    *) exec '"$(command -v id)"' "$@" ;;
esac'
    program "$login/ps" 'if [ -e "$HOME/.machine/old-process" ]; then echo 20001; else echo login; fi'
    program "$login/tar" "$(command -v tar)"' "$@"
code=$?
case "$*" in "-C $HOME/.machine/kept-"*) folder=$2 && [ ! -f "$HOME/.machine/change-copy" ] || . "$HOME/.machine/change-copy" ;; esac
exit "$code"'
    program "$login/find" 'spool="$HOME/.machine/spool" asked=" $* "
case "$asked" in *" $spool "*" -uid $(tail -n 1 "$HOME/.machine/numbers") "*)
    jobs=$('"$(command -v find)"' "$spool" -type f)
    echo "${jobs:-none}" >>"$HOME/.machine/looks"
    if [ "${asked#* -delete }" != "$asked" ]; then
        [ -z "$jobs" ] || : >"$HOME/.machine/job-found"
        [ -z "$jobs" ] || [ -e "$HOME/.machine/job-stays" ] || xargs rm -f <<<"$jobs"
    elif [ -z "$jobs" ] && [ -e "$HOME/.machine/job-found" ] && [ -e "$HOME/.machine/late-job" ]; then
        { if [ -e "$HOME/.machine/later-job" ]; then rm "$HOME/.machine/later-job"; else rm "$HOME/.machine/late-job"; fi; } && echo : >"$spool/crontabs/late"
    fi
    [ -z "$jobs" ] || [ "${asked#* -print }" = "$asked" ] || echo "$jobs" ;;
esac
[ "${2:-} ${3:-}" != "-maxdepth 0" ] || exit 0
if [ "${2:-} ${3:-}" = "-maxdepth 1" ]; then
    [ ! -e "$HOME/.machine/unreadable" ] || [ "$1" != "$(cat "$HOME/.machine/unreadable")" ] || exit 1
    exit 0
fi
case " $* " in *" -uid "*" -quit "*)
    for at in "$@"; do [ ! -e "$HOME/.machine/left-on" ] || [ "$at" != "$(cat "$HOME/.machine/left-on")" ] || echo "$at/left"; done
    [ ! -e "$HOME/.machine/find-fails" ] || exit 1
    if [ "$1" = / ] && [ -s "$HOME/.machine/vanishing" ]; then
        if [ -e "$HOME/.offbox-unclean" ]; then echo marked; else echo open; fi >>"$HOME/.machine/whole-looks"
        [ ! -e "$HOME/.machine/mount-edit" ] || { sed -f "$HOME/.machine/mount-edit" "$HOME/.machine/table" >"$HOME/.machine/table.new"; mv "$HOME/.machine/table.new" "$HOME/.machine/table"; rm "$HOME/.machine/mount-edit"; }
        [ ! -e "$HOME/.machine/mark-sticks" ] || { rm "$HOME/.offbox-unclean" && mkdir "$HOME/.offbox-unclean"; }
        if [ "$(wc -l <"$HOME/.machine/whole-looks" | tr -d " ")" -le "$(cat "$HOME/.machine/vanishing")" ]; then
            [ ! -e "$HOME/.machine/left-half" ] || echo /srv/left
            echo "find: failed to read file names from file system at or below '"'"'/var/lib/ascii-lazy/retired/usr'"'"': No such file or directory" >&2
            exit 1
        fi
    fi
    [ ! -e "$HOME/.machine/left-file" ] || echo "$HOME/.machine/left"
    [ "$1" != / ] || [ ! -e "$HOME/.machine/left-elsewhere" ] || echo /srv/left ;; *" -uid "*) ;; *) exec '"$(command -v find)"' "$@" ;; esac'
    program "$login/dpkg-query" 'awk -v want="${!#}" '"'"'$1 == want { printf "%s", $2; found = 1 } END { exit !found }'"'"' "$HOME/.machine/packages"'
    program "$login/apt-get" '[ "$1" != install ] || { echo install >>"$HOME/.machine/ssh-calls" && cp "'"$login"'/sshd" "$HOME/.machine/sshd-bin"; }
[ "$1" = download ] || exit 0
want=${!#}
[ ! -e "$HOME/.machine/gone-${want%%=*}" ] || exit 1
cp "'"$WORK"'/debs/${want%%=*}" "./${want%%=*}.deb"
[ ! -e "$HOME/.machine/other-${want%%=*}" ] || echo more >>"./${want%%=*}.deb"'
    program "$login/dpkg" 'shift
for deb in "$@"; do
    name=${deb##*/}
    [ -s "$deb" ] && cat "'"$WORK"'/debs/${name%.deb}" || exit 1
done >>"$HOME/.machine/packages"'
    program "$login/usermod" ':'
    program "$login/sshd" 'cp "$2" "$HOME/.machine/sshd-config" && [ ! -e "$HOME/.machine/sshd-fails" ] || exit 1
[ ! -e "$HOME/.machine/sshd-mute" ] || exit 0
nohup sleep 120 >/dev/null 2>&1 &
echo "$!" | tee "$(sed -n "s/^PidFile //p" "$2")" >"$HOME/.machine/sshd-pid"'
    program "$login/systemctl" '[ "$1" != mask ] || echo mask >>"$HOME/.machine/ssh-calls"
[ "$1" != is-active ] || cat "$HOME/.machine/ssh-state" 2>/dev/null || printf "inactive\ninactive\n"'
    program "$system/curl" 'case "$*" in
    *metadata.google.internal*)
        if [ -e "$HOME/.machine/service-account" ]; then printf "default/\n\n200"; else printf "\n404"; fi
        exit ;;
esac
url="${!#}"
while [ "$#" -gt 1 ]; do [ "$1" != -o ] || to="$2"; shift; done
case "$url" in
    https://nodejs.org/*) f=node ;; https://github.com/oven-sh/bun/*) f=bun ;; https://github.com/mvdan/sh/*) f=shfmt ;; https://github.com/jqlang/jq/*) f=jq ;;
    https://github.com/gitleaks/gitleaks/*) f=gitleaks ;; https://files.pythonhosted.org/*/shellcheck_py-*) f=shellcheck ;; https://files.pythonhosted.org/*/ruff-*) f=ruff ;;
    https://files.pythonhosted.org/*/pre_commit-*) f=precommit ;; https://files.pythonhosted.org/*/cfgv-*) f=cfgv ;; https://files.pythonhosted.org/*/identify-*) f=identify ;;
    https://files.pythonhosted.org/*/distlib-*) f=distlib ;; https://files.pythonhosted.org/*/virtualenv-*) f=virtualenv ;; https://files.pythonhosted.org/*/nodeenv-*) f=nodeenv ;;
    https://files.pythonhosted.org/*/filelock-*) f=filelock ;; https://files.pythonhosted.org/*/platformdirs-*) f=platformdirs ;; https://files.pythonhosted.org/*/python_discovery-*) f=pythondiscovery ;; https://files.pythonhosted.org/*/packaging-*) f=packaging ;;
    https://go.dev/dl/*) f=go ;; https://github.com/astral-sh/uv/*) f=uv ;; https://downloads.claude.ai/claude-code-releases/0.0.0/*) f=claude-broken ;; https://downloads.claude.ai/*) f=claude ;;
    https://github.com/adoptium/*) f=java ;; https://github.com/tlaplus/*) f=tlc ;; *) exit 22 ;;
esac
cp "'"$WORK"'/tools/$f" "$to"'
    cp "$system/curl" "$login/curl" || return 1
    while read -r tool; do
        PATH=/usr/local/bin:/usr/bin:/bin command -v "$tool" >/dev/null || program "$system/$tool" 'exit 1'
    done < <(sed -n '/^    at awk /,/ zstd /p' "$HERE/pr-check-offbox-keeper.sh" | sed -e 's/<.*//' -e 's/\\//' | xargs -n 1)
    while read -r name tool _; do printf '%s %s\n' "$name" "$tool" >"$WORK/debs/$name"; done < <(packages)
}
build_answer() {
    program "$WORK/answer" 'set -uo pipefail
cd "$1" || exit 9
nonce="" head="" tree="" base="" commit="" cut=false filter=. batch=shell
while IFS="=" read -r key value; do case "$key" in nonce | head | tree | base | commit) printf -v "$key" "%s" "$value" ;; esac; done <meta
pack() { gzip -c | base64 | tr -d "\n"; }
suites() { awk -F "\t" -v kind="$batch" '"'"'$1 == kind { print $2 }'"'"' jobs; }
line_of() { echo "[PASS] $1 (1s)"; }
code() { echo 0; }
body() {
    case "$1:${3:-}" in
        shell: | daily:) suites | while read -r suite; do line_of "$suite"; done >"$2.lines"; cat "$2.lines"; printf "== Summary ==\n PASS: %s\n skipped=0 deferred=0\n" "$(grep -c "^\[PASS\]" "$2.lines")"; rm "$2.lines" ;;
        js:node) printf "# pass 1\n# fail 0\nOFFBOX-NODE ended /there/%s\n" "$2" ;;
        js:bun) printf " 1 pass\n 0 fail\nRan 1 test across 1 file. [1.00ms]\n" ;;
        js:vitest) printf "      Tests  1 passed (1)\n" ;;
        fast:) printf "OFFBOX-FAST roots %s\nOFFBOX-FAST record %s\n" "$(printf "top\t/there\n" | pack)" "$(printf "status\tcomplete\n" | pack)" ;;
        commands:) printf "ok   one command\nOK documented commands: 1 rows, every row passes the chain\n" ;;
    esac
}
first() { printf "OFFBOX-LOG %s %s %s %s\n" "$nonce" "$head" "$1" "$2"; }
last() { printf "\nOFFBOX-END %s %s\n" "$nonce" "$(code "$1" "$2")"; }
whole() { first "$1" "$2"; body "$@"; last "$1" "$2"; }
manifest() { suites | sed "s/^/ran 0 /"; }
skips() { :; }
answer_head() { echo "$commit"; }
answer_of() { jq -cn --arg h "$(answer_head)" --arg b "$base" "{v: 1, base: \$b, head: \$h, models: [{id: \"m\", verdict: \"CLEAR-BOUNDED\", reason: \"\", infra: null, bundle: \"/there/m/bundle.json\", started: true, file: null}]}"; }
replay_names() { echo m/bundle.json; echo m/1-tlc.log; }
replay_of() {
    grep -q "^replay" jobs || { echo null; return; }
    jq -cn --arg answer "$(answer_of | pack)" --argjson files "$(replay_names | while read -r name; do printf "%s\t%s\n" "$name" "$(echo made | pack)"; done | jq -Rnc "[inputs | split(\"\t\") | {(.[0]): .[1]}] | add // {}")" "{answer: \$answer, error: \"\", files: \$files}"
}
[ ! -f "$2.edit" ] || . "$2.edit"
{
    [ -z "$(suites)" ] || printf "shell\tbatch\t%s\n" "$(whole shell batch | pack)"
    batch=daily
    [ -z "$(suites)" ] || printf "daily\tdaily\t%s\n" "$(whole daily daily | pack)"
    while IFS="	" read -r kind name sign; do
        [ "$kind" = shell ] || [ "$kind" = daily ] || printf "%s\t%s\t%s\n" "$kind" "$name" "$(whole "$kind" "$name" ${sign:+"$sign"} | pack)"
    done <jobs
} | jq -Rnc --arg nonce "$nonce" --arg tree "$tree" --argjson cut "$cut" --arg manifest "$(manifest | pack)" --arg skips "$(skips | pack)" --arg daily "$(batch=daily; manifest | pack)" --arg daily_skips "$(batch=daily; skips | pack)" '"'"'
    {nonce: $nonce, cut: $cut, before: $tree, after: $tree, changed: [], files: {manifest: $manifest, skips: $skips, "daily-manifest": $daily, "daily-skips": $daily_skips},
     jobs: [inputs | split("\t") | {kind: .[0], name: .[1], log: .[2]}]}'"'"' | jq -c --argjson replay "$(replay_of)" "if \$replay == null then . else . + {replay: \$replay} end | $filter"'
    program "$WORK/pool" 'set -uo pipefail
if [ "$1" = never-boat ]; then
    [ ! -f "$HOME/stub/never-boat" ] || exec /bin/bash "$HOME/stub/never-boat"
    exec /bin/bash "$0.real" "$@"
fi
me=${0##*/} me=${me%-pool.sh} d="$HOME/stub"
if [ "$1" = status ]; then
    echo "$*" >>"$d/$me.status"
    printf "{\"remote\":{\"vm_hours_remaining\":%s}}\n" "$(cat "$d/hours" 2>/dev/null || echo 171)"
    exit
fi
echo "$*" >>"$d/$me.calls"
env | LC_ALL=C sort >"$d/$me.env"
while [ "$1" != --payload ]; do shift; done
does=$(sed -n "$(wc -l <"$d/$me.calls" | tr -d " ")p" "$d/$me.does" 2>/dev/null)
case "$does" in
    "" | answer* | half*) ;;
    hang) echo "boat-pool: started bx_1 (slot s1)" >&2; echo "so far"; trap "echo last words; exit 143" TERM; : >"$d/hangs"; while :; do sleep 0.1; done ;;
    *) read -r nap rc said <<<"$does"; sleep "$nap"; printf "$me-pool: %b\n" "$said" >&2; [ ! -e "$d/$me.errors" ] || cat "$d/$me.errors" >&2; [ ! -e "$d/$me.prints" ] || cat "$d/$me.prints"; exit "$rc" ;;
esac
[ ! -e "$d/$me.errors" ] || cat "$d/$me.errors" >&2
if [ "$me" = google ]; then echo "google-pool: leased g1 203.0.113.1" >&2; else echo "boat-pool: started bx_1 (slot s1)" >&2; fi
rm -rf "$d/sent" && cp -R "$2" "$d/sent" && "$0.answer" "$2" "$d/$me" | base64 | tr -d "\n" >"$d/frame"
{ printf "OFFBOX1 %s " "$({ sha256sum "$d/frame" 2>/dev/null || shasum -a 256 "$d/frame"; } | cut -d " " -f 1)"; cat "$d/frame"; echo; } >"$d/line"
case "$does" in half*) head -c 200 "$d/line" >"$d/line.half"; mv "$d/line.half" "$d/line" ;; esac
if [ "$me" = google ]; then cat "$d/line"; else jq -Rsc "{stdout: ., stderr: \"\", exitCode: 0}" "$d/line"; fi
case "$does" in answer?*) exit "${does#answer}" ;; half?*) exit "${does#half}" ;; esac'
}
extend_anchor() {
    local client="$ANCHOR/scripts/cr/pr-check-offbox.sh" keeper="$ANCHOR/scripts/cr/pr-check-offbox-keeper.sh" guest="$ANCHOR/scripts/cr/pr-check-offbox.guest.sh" name sum
    mkdir -p "$ANCHOR/scripts/vm/google" "$ANCHOR/scripts/testing" && cp "$HERE/pr-check-offbox-checkout.sh" "$HERE/pr-check-offbox-keeper.sh" "$HERE/pr-check-offbox-nonshell.sh" "$ANCHOR/scripts/cr/" &&
        cp "$REPO/scripts/vm/google/google-pool.sh" "$ANCHOR/scripts/vm/google/" && pin_python || return 1
    repin .github/ci-image/Dockerfile 'ARG JQ_SHA256=' jq && sum=$(sed -n 's/^ARG JQ_SHA256=//p' "$ANCHOR/.github/ci-image/Dockerfile") && repin .github/ci-image/Dockerfile 'ARG GITLEAKS_SHA256=' gitleaks &&
        sed "s/^\(ARG JQ_SHA256=\).*/\1$sum/" "$ANCHOR/.github/ci-image/Dockerfile" >"$ANCHOR/Dockerfile.new" && mv "$ANCHOR/Dockerfile.new" "$ANCHOR/.github/ci-image/Dockerfile" || return 1
    program "$ANCHOR/scripts/cr/impacted-suites.sh" 'case "$1:${2:-}" in
    --runner:*vitest*) echo "vitest run $2" ;;
    --run:*vitest*) cat "$2"; ! grep -q unexpectedly "$2" ;;
    --run:scripts/handover/chief-kit/readiness-tools.test.mjs)
        bash scripts/handover/chief-kit/readiness-adapter-suite.sh ;;
    --fast-local:*)
        read -r status code <fast.txt
        commit=${2#*..} run="$(git rev-parse --absolute-git-dir)/fast-local/${2#*..}.d/run1"
        mkdir -p "$run/P1" && printf "status\t%s\n" "$status" >"$run/../../$commit.tsv" && echo "scripts/t/test-ok.sh" >"$run/P1/list"
        exit "$code" ;;
    *) exit 2 ;;
esac'
    printf '%s\n' 'cat "$DOCCMD_SRC_ROOT/commands.txt"' '! grep -q exit-1 "$DOCCMD_SRC_ROOT/commands.txt"' >"$ANCHOR/scripts/testing/test-documented-commands.sh"
    printf 'skip\t%s\t%s\n' "$T/test-daily.sh" "it runs once a day" >>"$ANCHOR/scripts/ci/suite-reasons.tsv"
    swap "$client" 'eval "home=~$user"' 'home=$OFFBOX_TEST_HOME'
    swap "$client" '$(node "${BASH_SOURCE[0]%/*}/../lib/policy-home.cjs" path)' '$OFFBOX_TEST_HOME/.himmel/config.json'
    swap "$client" '"PATH=/usr/local/bin:' '"PATH=$home/.local/bin:/usr/local/bin:'
    swap "$client" 'rest() { read -r -t 1 <>"$tmp/tick" || :; }' 'rest() { sleep 0.1; }'
    swap "$ANCHOR/scripts/vm/google/google-pool.sh" $'        sleep 1\n        n=$((n + 1))' $'        sleep 0.1\n        n=$((n + 1))'
    swap "$ANCHOR/scripts/vm/google/google-pool.sh" 'while IFS= read -r -t 120 _' 'while IFS= read -r -t 30 _'
    swap "$keeper" 'PATH=/usr/local/sbin:' "PATH=$WORK/stand-ins/login:/usr/local/sbin:"
    swap "$keeper" 'system=/usr/local/bin:' "system=\$HOME/.machine/tools:$WORK/stand-ins/system:/usr/local/bin:"
    swap "$keeper" 'kept="/var/lib/' 'kept="$HOME/.machine/kept-'
    swap "$keeper" '    at awk ' '    made-up-tool at awk '
    swap "$keeper" '/var/spool/cron' '"$HOME"/.machine/spool'
    ! grep -q '</proc/self/mounts' "$keeper" || swap "$keeper" '</proc/self/mounts' '<"$HOME"/.machine/table'
    swap "$keeper" 'system_bin=/usr/local/bin' 'system_bin="$HOME/.machine/system-bin"'
    swap "$keeper" 'os_release=/etc/os-release' 'os_release="$HOME/.machine/os-release"'
    swap "$keeper" 'rented=/etc/' 'rented="$HOME"/.machine/'
    swap "$keeper" 'sshd=/usr/sbin/sshd' 'sshd="$HOME/.machine/sshd-bin"'
    swap "$keeper" 'mkdir -p /run/sshd' 'mkdir -p "$HOME/.machine/run-sshd"'
    printf '[url "file://%s/public.git"]\n\tinsteadOf = https://github.com/acme/repo.git\n[protocol "file"]\n\tallow = always\n' "$WORK" >"$WORK/address"
    ! grep -q GIT_CONFIG_GLOBAL=/dev/null "$guest" || swap "$guest" GIT_CONFIG_GLOBAL=/dev/null "GIT_CONFIG_GLOBAL=$WORK/address"
    while read -r name _; do
        [ "$name" != python3 ] || continue
        sum=$({ sha256sum "$WORK/debs/$name" 2>/dev/null || shasum -a 256 "$WORK/debs/$name"; } | cut -d ' ' -f 1)
        swap "$client" "$(packages | awk -v want="$name" '$1 == want { print $3 }')" "$sum"
    done < <(packages)
}
publish() {
    (cd "$ANCHOR" && { [ -d .git ] || git init -q -b anchor .; } && git add -A && git_as commit -qm anchor && git push -qf "$WORK/public.git" "HEAD:refs/heads/$1" && git update-ref "refs/remotes/origin/$1" HEAD) ||
        { echo "FAIL cannot publish the copy in use"; exit 1; }
}
own_anchor() { cp -R "$WORK/anchor" "$CASE/anchor" && ANCHOR="$CASE/anchor" CLIENT="$CASE/anchor/scripts/cr/pr-check-offbox.sh"; }

new_case() {
    CASE="$WORK/case-$1" OUT=/nonexistent RUNS=0 LIST=() SEAMS=() rc=""
    ANCHOR="$WORK/anchor" CLIENT="$WORK/anchor/scripts/cr/pr-check-offbox.sh" CASE_NAME="$1"
    F="$CASE/fake" WT="$CASE/wt" ACCOUNT="$CASE/home/.himmel/vm/boat"
    echo "== $1 =="
    mkdir -p "$CASE/bin" "$F" "$CASE/tmp" "$ACCOUNT" "$CASE/evidence/gates" "$CASE/home/.himmel/vm/boat-pool/prepublish" || exit 1
    cp -R "$WORK/template" "$WT" && cp "$ANCHOR/scripts/vm/boat/fixtures/fake-boat-cli.sh" "$CASE/bin/boat" && chmod +x "$CASE/bin/boat" || exit 1
    echo "$$" >"$CASE/home/.himmel/vm/boat-pool/prepublish/watcher.pid"
    echo object >"$F/json"
    echo '{"policy":{"PREPUBLISH_OFFBOX":"boat"}}' >"$CASE/home/.himmel/config.json"
    printf '[url "file://%s/public.git"]\n\tinsteadOf = https://github.com/acme/repo.git\n[protocol "file"]\n\tallow = always\n' "$WORK" >"$CASE/home/.gitconfig"
    jq -cn --arg e "$CASE/evidence" '{account_id: "acct_1", plan: "trial", evidence_dir: $e}' >"$ACCOUNT/config.json"
    local gate plan
    for gate in go-live oc1 oc4 oc5; do
        plan=both
        [ "$gate" != oc1 ] || plan=trial
        jq -cn --arg g "$gate" --arg p "$plan" '{gate: $g, decision: "yes", account_id: "acct_1", plan: $p, date: "2026-01-02T09:00:00Z", recorded_by: "operator"}' >"$CASE/evidence/gates/$gate.json"
    done
    jq -cn '{canStart: true, nextStartDollars: 0, activeSandboxes: 0, maxActiveSandboxes: 100, sandboxPlanKey: "trial", keepGoing: {mode: "fail"},
        trialComputeUsedSeconds: 0, trialComputeCapSeconds: 90000,
        starts: {minute: {limit: 100, used: 0}, hour: {limit: 100, used: 0}, day: {limit: 200, used: 0}}}' >"$F/limits.json"
    shim curl 'url="${!#}"
while [ "$#" -gt 1 ]; do [ "$1" != -o ] || to="$2"; shift; done
echo "$url" >>"${0%/*}/../curl.log"
case "$url" in
    https://nodejs.org/*) f=node ;; https://github.com/oven-sh/bun/*) f=bun ;; https://github.com/mvdan/sh/*) f=shfmt ;;
    https://files.pythonhosted.org/*/shellcheck_py-*) f=shellcheck ;; https://files.pythonhosted.org/*/ruff-*) f=ruff ;; https://go.dev/dl/*) f=go ;; https://github.com/astral-sh/uv/*) f=uv ;;
    https://downloads.claude.ai/*) f=claude ;; *) exit 22 ;;
esac
cp '"'$WORK/tools'"'/"$f" "$to"'
    write note.txt changed
}
shim() { printf '#!/usr/bin/env bash\n%s\n' "$2" >"$CASE/bin/$1" && chmod +x "$CASE/bin/$1"; }
write() { (cd "$WT" && printf '%s\n' "$2" >"$1" && git add -A && git_as commit -qm "private message $1") || exit 1; }
in_env() { env -i PATH="$CASE/bin:$PATH" HOME="$CASE/home" TMPDIR="$CASE/tmp" HIMMEL_REPO="$ANCHOR" OFFBOX_TEST_HOME="$CASE/home" ${SEAMS[@]+"${SEAMS[@]}"} "$@"; }
client() { (cd "$WT" && in_env "$CLIENT_BASH" "$CLIENT" "$@") >"$CASE/stdout" 2>"$CASE/err"; rc=$?; }
offbox() {
    local s
    RUNS=$((RUNS + 1)) OUT="$CASE/out$RUNS"
    for s in "${LIST[@]}"; do echo "$T/test-$s.sh"; done >"$CASE/list"
    client run --mode batch --base "$BASE" --head "$(git -C "$WT" rev-parse HEAD)" --list "$CASE/list" --jobs 1 --out "$OUT" "$@"
}
rc_is() { [ "$rc" = "$1" ]; }
no_calls() { [ ! -s "$F/calls.log" ]; }
calls_are() { [ "$(grep -c -- "^$1" "$F/calls.log" 2>/dev/null)" = "$2" ]; }
silent() { [ ! -s "$CASE/stdout" ] && [ ! -s "$CASE/err" ] && [ ! -e "$OUT" ] && [ ! -e "$WT/.git/offbox-runs.jsonl" ]; }
audit() { tail -n 1 "$WT/.git/offbox-runs.jsonl" | jq -r "$1"; }
audit_is() { [ "$(audit "$1")" = "$2" ]; }
sent() { [ "$(cat "$OUT/list")" = "$(printf "$T/test-%s.sh\n" "$@")" ]; }
rows() {
    local want="" r
    for r in "$@"; do want="$want$T/test-${r%%=*}.sh	${r#*=}"$'\n'; done
    [ "$rc" = 0 ] && [ -f "$OUT/verdicts" ] && [ "$(cut -f 1-3 "$OUT/verdicts" | tr '\t' ' ')" = "$(printf '%s' "$want" | tr '\t' ' ')" ]
}
refused() {
    [ "$rc" = 75 ] && [ "$(grep '^OFFBOX none: ' "$CASE/err")" = "OFFBOX none: $1" ] && [ -d "$OUT" ] && [ -z "$(ls -A "$OUT")" ] && audit_is .outcome "$1"
}
guest_root() { find "$F/sandboxes/$1" -type d -name himmel-offbox -prune; }

setting_off() {
    LIST=(ok)
    offbox
    check "$1: exit 3" rc_is 3
    check "$1: no output, no file" silent
    check "$1: no CLI call" no_calls
    client enabled
    check "$1: enabled says 3" rc_is 3
}
case_off_is_silent() {
    client enabled
    check "off-is-silent: control: the setting on: enabled says 0" rc_is 0
    echo '{"policy":{"PREPUBLISH_OFFBOX":"yes"}}' >"$CASE/home/.himmel/config.json"
    setting_off "off-is-silent (another value)"
    echo '{"PREPUBLISH_OFFBOX":"boat"}' >"$CASE/home/.himmel/config.json"
    setting_off "off-is-silent (outside policy)"
    rm "$CASE/home/.himmel/config.json"
    setting_off "off-is-silent (no file)"
}
case_relay_starts_nothing() {
    local pool="$CASE/relay"
    mkdir "$pool" && printf 'boat-pool: first\nother: no\nboat-pool: in two ' >"$pool/stderr" || return 1
    (
        export tmp="$pool" pool_pid=none rounds=0
        eval "$(sed -n '/^plain()/p; /^relay() {/,/^}/p' "$CLIENT")"
        for name in wc sed grep tr cut awk head tail cat; do eval "$name() { echo $name >>\"$pool/starts\"; command $name \"\$@\"; }"; done
        eval 'sleep() { echo sleep >>"$pool/starts"; rest; }
        rest() {
            rounds=$((rounds + 1))
            echo >>"$pool/rounds"
            case "$rounds" in
                4) printf "parts\n" >>"$pool/stderr" ;;
                8) printf "google-pool: last\nboat-pool: not complete" >>"$pool/stderr" ;;
            esac
        }
        kill() { [ "$*" = "-0 none" ] && [ "$rounds" -lt 8 ]; }'
        relay
    ) 2>"$pool/told"
    check "relay-starts-nothing: control: it waited eight rounds" test "$(wc -l <"$pool/rounds")" -eq 8
    check "relay-starts-nothing: each complete line of a pool once, one written in two parts and one written as the pool ended too" test "$(cat "$pool/told")" = $'boat-pool: first\nboat-pool: in two parts\ngoogle-pool: last'
    check "relay-starts-nothing: two programs for each line told, none for a round without news" test "$(wc -l <"$pool/starts")" -eq 6
}
case_batch_named_second() {
    local -a args
    echo "$T/test-ok.sh" >"$CASE/list"
    OUT="$CASE/out"
    args=(--base "$BASE" --head "$(git -C "$WT" rev-parse HEAD)" --list "$CASE/list" --jobs 1 --out "$OUT")
    jobs_are ok
    answer_here ''
    check "batch-named-second: control: judge without a mode" says ok pass 0
    OUT="$CASE/out"
    client judge --mode batch --sent "$CASE/sent" --answer "$CASE/answer" "${args[@]}"
    check "batch-named-second: judge takes no mode" test "$rc" = 2 -a ! -e "$OUT"
    echo '{"policy":{"PREPUBLISH_OFFBOX":"google"}}' >"$CASE/home/.himmel/config.json"
    client run --mode all --mode batch "${args[@]}"
    check "batch-named-second: the setting is asked all the same" rc_is 3
    check "batch-named-second: no output, no file" silent
    check "batch-named-second: no CLI call" no_calls
    echo '{"policy":{"PREPUBLISH_OFFBOX":"boat"}}' >"$CASE/home/.himmel/config.json"
}
case_env_does_not_enable() {
    mkdir "$CASE/other" && mv "$CASE/home/.himmel/config.json" "$CASE/other/config.json"
    SEAMS=(PREPUBLISH_OFFBOX=boat HIMMEL_CONFIG_DIR="$CASE/other")
    setting_off env-does-not-enable
}
case_symlinked_config_is_off() {
    mv "$CASE/home/.himmel/config.json" "$CASE/config.json" && ln -s "$CASE/config.json" "$CASE/home/.himmel/config.json"
    setting_off symlinked-config-is-off
}
case_test_variable_refused() {
    local fixture
    printf '#!/usr/bin/env bash\necho "$*" >>%q\nexit 1\n' "$CASE/sentinel.log" >"$CASE/sentinel" && chmod +x "$CASE/sentinel"
    mkdir "$CASE/payload" && echo x >"$CASE/payload/x.txt"
    LIST=(ok)
    for fixture in "" 1; do
        SEAMS=(HIMMEL_BOAT_TEST=1 HIMMEL_BOAT_BIN="$CASE/sentinel" HIMMEL_BOAT_STATE="$ACCOUNT" HIMMEL_BOAT_EVIDENCE="$CASE/evidence"
            HIMMEL_BOAT_POOL_STATE="$CASE/home/.himmel/vm/boat-pool")
        [ -z "$fixture" ] || SEAMS+=(HIMMEL_TEST_FIXTURE=1)
        in_env bash "$ANCHOR/scripts/vm/boat/boat-pool.sh" run --billed --pool prepublish --payload "$CASE/payload" -- true >/dev/null 2>&1
        check "test-variable-refused${fixture:+ (fixture)}: control: the pool reaches the caller's CLI" test -s "$CASE/sentinel.log"
        : >"$CASE/sentinel.log"
        offbox
        check "test-variable-refused${fixture:+ (fixture)}: refused" refused "HIMMEL_BOAT_TEST is set, so the pool would run the caller's CLI"
        check "test-variable-refused${fixture:+ (fixture)}: the caller's CLI is not reached" test ! -s "$CASE/sentinel.log"
    done
}
case_result_argument_refused() {
    LIST=(ok)
    offbox --verdicts "$CASE/list"
    check "result-argument-refused: exit 2" rc_is 2
    check "result-argument-refused: named" grep -qF "unknown option --verdicts" "$CASE/err"
    check "result-argument-refused: no CLI call" no_calls
    offbox --cap SUITE_LOCK_DIR=1
    check "result-argument-refused: a cap outside the list: exit 2" rc_is 2
    mkdir "$CASE/out3"
    offbox
    check "result-argument-refused: an --out that exists: exit 2" rc_is 2
}
case_raw_key_named() {
    LIST=(ok)
    SEAMS=(GH_TOKEN=placeholder)
    offbox
    check "raw-key-named: refused" refused "refused environment variable GH_TOKEN"
    check "raw-key-named: no CLI call" no_calls
}
case_login_in_origin() {
    LIST=(ok)
    git -C "$WT" remote set-url origin https://someone:placeholder@github.com/acme/repo.git
    offbox
    check "login-in-origin: refused" refused "remote.origin.url is not a plain github.com URL"
    check "login-in-origin: the login is not printed" sh -c '! grep -q placeholder "$1" "$2"' _ "$CASE/err" "$WT/.git/offbox-runs.jsonl"
    check "login-in-origin: no CLI call" no_calls
}
case_start_refused() {
    LIST=(ok)
    jq '.canStart = false' "$F/limits.json" >"$F/limits.new" && mv "$F/limits.new" "$F/limits.json"
    offbox
    check "start-refused: refused" refused "admission refused: account-cannot-start"
    check "start-refused: nothing started" calls_are new 0
}
case_branch_row_ignored() {
    LIST=(unlisted)
    write scripts/ci/suite-reasons.tsv "offbox	$T/test-unlisted.sh	$T/test-unlisted.sh"
    offbox
    check "branch-row-ignored: refused" refused "no suite may leave the station for this head"
    check "branch-row-ignored: no CLI call" no_calls
}
git_logged() {
    shim git 'echo "$*" >>"${0%/*}/../git.log"
case " $* " in *" diff "*) [ ! -e "${0%/*}/../fail-diff" ] || exit 128 ;; esac
exec '"$(command -v git)"' "$@"'
}
nothing_packed() { grep -q ' diff ' "$CASE/git.log" && ! grep -q 'pack-objects\|commit-tree' "$CASE/git.log"; }
case_fenced_quoted_name() {
    LIST=(ok)
    git_logged
    write "$PEM" x
    offbox
    check "fenced-quoted-name (accent): refused" refused "the diff holds the fenced path $(in_env "$CLIENT_BASH" -c 'printf %q "$1"' _ "$PEM")"
    git -C "$WT" reset -q --hard HEAD~1
    write "$KEY" x
    offbox
    check "fenced-quoted-name (quote): refused" refused "the diff holds the fenced path a\\\"b.key"
    check "fenced-quoted-name: no pack" nothing_packed
    check "fenced-quoted-name: no CLI call" no_calls
}
case_recorded_session() {
    LIST=(ok)
    git_logged
    write note.txt '{"type":"session_meta","payload":{"id":"made-up"}}'
    echo clean >"$WT/note.txt"
    offbox
    check "recorded-session: checks the commit" refused "remove note.txt from the change before sending it: recorded session or unreadable file"
    check "recorded-session: no pack" nothing_packed
    check "recorded-session: no CLI call" no_calls
    git -C "$WT" rm -q helper.txt && write note.txt clean || exit 1
    : >"$WT/.git/offbox-copies"
    offbox
    check "recorded-session: list cannot be saved" refused "cannot save the list of files to send"
    check "recorded-session: still no CLI call" no_calls
    rm "$WT/.git/offbox-copies"
    offbox
    check "recorded-session: clean change sent" calls_are push 1
    check "recorded-session: list skips deletion" test "$(tr '\0' '\n' <"$WT"/.git/offbox-copies/copy-*)" = note.txt
}
case_diff_fails() {
    LIST=(ok)
    git_logged
    : >"$CASE/fail-diff"
    offbox
    check "diff-fails: refused" refused "cannot list the changed files"
    check "diff-fails: no pack" nothing_packed
    check "diff-fails: no CLI call" no_calls
}
sourced_files() {
    local s="$1" p d
    awk '!/^[[:space:]]*#/ && /(^|[^[:alnum:]_.\/])(\.|source) "\$/ {
        l = $0
        while (match(l, /\/[A-Za-z0-9_.\/-]+\.sh/)) { print substr(l, RSTART, RLENGTH); l = substr(l, RSTART + RLENGTH) }
    }' "$REPO/$s" | sed -E 's,^/(\.\./)*,,' | sort -u | while IFS= read -r p; do
        for d in "${s%/*}/" scripts/ scripts/lib/ ""; do
            if [ -f "$REPO/$d$p" ]; then printf '%s\n' "$d$p"; break; fi
        done
    done
}
case_rows_are_sound() {
    local kind s files f bad="" n=0 table
    table="$(cat "$REPO/scripts/ci/suite-reasons.tsv")"
    . "$REPO/scripts/lib/suite-bwrap.sh"
    while IFS=$'\t' read -r kind s files; do
        [ "$kind" = offbox ] || continue
        n=$((n + 1))
        [ "${files%% *}" = "$s" ] || bad="$bad $s:first"
        for f in $files; do [ -f "$REPO/$f" ] || bad="$bad $f:missing"; done
        for f in $(sourced_files "$s"); do
            case " $files " in *" $f "*) ;; *) bad="$bad $s:does-not-name:$f" ;; esac
        done
        ! grep -q "^skip	$s	" <<<"$table" || bad="$bad $s:skip"
        ! _sb_direct_reason "$s" >/dev/null || bad="$bad $s:direct"
    done <<<"$table"
    check "rows-are-sound: $n rows, bad:${bad:- none}" test "$n" -gt 0 -a -z "$bad"
    s="$(sourced_files scripts/handover/chief-kit/test-go-gates.sh)"
    check "rows-are-sound: a library sourced through bash -c is seen" grep -Fxq scripts/lib/go-gate.sh <<<"$s"
    check "rows-are-sound: a helper beside the suite is seen" grep -Fxq scripts/handover/chief-kit/testlib-go.sh <<<"$s"
}
case_shipped_rows_are_sent() {
    own_anchor || exit 1
    local table="$ANCHOR/scripts/ci/suite-reasons.tsv" n helper=scripts/handover/chief-kit/tests/testlib-ready-check.sh
    local one='[.none[] | select(. == "scripts/handover/chief-kit/test-ready-check.sh")] | length'
    cp "$REPO/scripts/ci/suite-reasons.tsv" "$table" || exit 1
    jq '.canStart = false' "$F/limits.json" >"$F/limits.new" && mv "$F/limits.new" "$F/limits.json" || exit 1
    awk -F '\t' '$1 == "offbox" {print $2}' "$table" >"$CASE/shipped"
    n="$(wc -l <"$CASE/shipped" | tr -d ' ')" OUT="$CASE/out-all"
    client run --mode batch --base "$BASE" --head "$(git -C "$WT" rev-parse HEAD)" --list "$CASE/shipped" --jobs 1 --out "$OUT"
    check "shipped-rows-are-sent: all $n listed suites are picked" audit_is '.none[]' "$(cat "$CASE/shipped")"
    check "shipped-rows-are-sent: test-ready-check.sh is one of them" audit_is "$one" 1
    for part in b c d e h i j k 25e; do
        check "shipped-rows-are-sent: test-ready-check-$part.sh is one of them" \
            grep -qx "scripts/handover/chief-kit/test-ready-check-$part.sh" "$CASE/shipped"
    done
    mkdir -p "$WT/${helper%/*}" && write "$helper" edited
    OUT="$CASE/out-helper"
    client run --mode batch --base "$BASE" --head "$(git -C "$WT" rev-parse HEAD)" --list "$CASE/shipped" --jobs 1 --out "$OUT"
    check "shipped-rows-are-sent: a head that edits a shared helper keeps its suites" \
        audit_is '.none[]' "$(awk -F '\t' -v f="$helper" '$1 == "offbox" && index(" " $3 " ", " " f " ") == 0 {print $2}' "$table")"
    check "shipped-rows-are-sent: that head keeps test-ready-check.sh" audit_is "$one" 0
}

case_unlisted_stays() {
    LIST=(unlisted ok)
    offbox
    check "unlisted-stays: only the listed suite is sent" sent ok
    check "unlisted-stays: only it runs in the guest" test "$(grep '^ran ' "$OUT/manifest")" = "ran 0 $T/test-ok.sh"
    check "unlisted-stays: verdicts" rows "ok=pass	0"
}
case_edited_suite_stays() {
    LIST=(ok ok2 ok3)
    write "$T/test-ok.sh" 'command -v "$t" || exit 0'
    offbox
    check "edited-suite-stays: the clean siblings are sent" sent ok2 ok3
    git -C "$WT" reset -q --hard HEAD~1
    write helper.txt edited
    offbox
    check "edited-suite-stays: a head that edits a helper of the row keeps the suite" sent ok ok2
}
case_warm_other_worktree() {
    LIST=(only)
    git -C "$WT" checkout -q -b one
    write only-a.txt a
    write expected.txt only-a.txt
    offbox
    check "warm-other-worktree: first branch" rows "only=pass	0"
    git -C "$WT" checkout -q -B two "$BASE"
    write only-b.txt b
    write expected.txt only-b.txt
    offbox
    check "warm-other-worktree: second branch sees only its own files" rows "only=pass	0"
    check "warm-other-worktree: the same sandbox" audit_is '[.start, .sandbox] | join(" ")' "reused bx_fake1"
}
case_cached_tool_changed() {
    local root
    LIST=(tool)
    offbox
    check "cached-tool-changed: first run" rows "tool=pass	0"
    root="$(guest_root bx_fake1)"
    printf '#!/bin/sh\necho planted\n' | tee "$root/dl/shfmt" "$root/run/bin/shfmt" >/dev/null
    offbox
    check "cached-tool-changed: the second run uses the pinned bytes" rows "tool=pass	0"
    check "cached-tool-changed: the same sandbox" audit_is .start reused
    check "cached-tool-changed: only the changed archive is fetched again" test "$(grep -c mvdan "$CASE/curl.log") $(wc -l <"$CASE/curl.log" | tr -d ' ')" = "2 9"
}
case_root_guest_refused() {
    LIST=(ok)
    shim id 'if [ "$*" = -u ]; then echo 0; else exec '"$(command -v id)"' "$@"; fi'
    offbox
    check "root-guest-refused: refused" refused "the sandbox run ended with exit 1: refused root, for which some suites skip cases"
}
case_audit_line() {
    LIST=(ok)
    offbox
    SEAMS=(GH_TOKEN=placeholder)
    offbox
    SEAMS=()
    LIST=(unlisted)
    offbox
    check "audit-line: one valid line for each attempt" test "$(jq -c 'select(.time and .mode == "batch" and .head and .tree and .outcome and (.seconds | type) == "number")' "$WT/.git/offbox-runs.jsonl" | wc -l | tr -d ' ')" = 3
    check "audit-line: nothing else in the file" test "$(wc -l <"$WT/.git/offbox-runs.jsonl" | tr -d ' ')" = 3
}
case_interrupted() {
    local pid
    LIST=(pause1)
    echo "$T/test-pause1.sh" >"$CASE/list"
    OUT="$CASE/out1"
    (cd "$WT" && exec env -i PATH="$CASE/bin:$PATH" HOME="$CASE/home" TMPDIR="$CASE/tmp" HIMMEL_REPO="$ANCHOR" "$CLIENT_BASH" "$CLIENT" run --mode batch \
        --base "$BASE" --head "$(git rev-parse HEAD)" --list "$CASE/list" --jobs 1 --out "$OUT") >"$CASE/stdout" 2>"$CASE/err" &
    pid=$!
    for _ in $(seq 300); do ! grep -q '^exec .*guest.sh' "$F/calls.log" 2>/dev/null || break; sleep 0.1; done
    kill -TERM "$pid"
    wait "$pid"
    rc=$?
    check "interrupted: exit 143" rc_is 143
    check "interrupted: nothing is left in --out" test -d "$OUT" -a -z "$(ls -A "$OUT")"
    check "interrupted: audit" audit_is .outcome interrupted
    for _ in $(seq 300); do [ ! -s "$F/ended.log" ] || break; sleep 0.1; done
    check "interrupted: its sandbox is deleted" test "$(cat "$F/ended.log")" = "delete bx_fake1"
}

jobs_are() {
    local j
    for j in "$@"; do
        case "$j" in
            fast) printf 'fast\tfast-local\n' ;;
            commands) printf 'commands\tdocumented-commands\n' ;;
            lint) printf 'lint\tchanged-lines\n' ;;
            replay) printf 'replay\tmodel-replay\n' ;;
            *.ts | *.mjs) printf 'js\t%s\n' "$T/$j" ;;
            *) printf 'shell\t%s\n' "$T/test-$j.sh" ;;
        esac
    done >"$CASE/jobs"
}
ask() {
    RUNS=$((RUNS + 1)) OUT="$CASE/out$RUNS"
    local order=$1
    shift
    client run --mode all --order "$order" --base "$BASE" --head "$(git -C "$WT" rev-parse HEAD)" --jobs-file "$CASE/jobs" --jobs 2 --js-jobs 2 --out "$OUT" "$@"
}
job_name() { case "$1" in replay) echo model-replay ;; fast) echo fast-local ;; commands) echo documented-commands ;; lint) echo changed-lines ;; *.ts | *.mjs) echo "$T/$1" ;; *) echo "$T/test-$1.sh" ;; esac; }
says() { [ "$(awk -F '\t' -v name="$(job_name "$1")" '$1 == name { print $2, $3, $5 }' "$OUT/verdicts")" = "$2 $3 ${4:-}" ]; }
ran_at() { [ "$rc" = 0 ] && [ "$(cat "$OUT/place")" = "$1" ]; }
nothing() { [ "$rc" = "$1" ] && [ "$(grep '^OFFBOX none: ' "$CASE/err")" = "OFFBOX none: $2" ] && [ -z "$(ls -A "$OUT")" ]; }
asked() { [ "$(wc -l <"$STUB/google.calls" | tr -d ' ') $(wc -l <"$STUB/boat.calls" | tr -d ' ')" = "$1 $2" ]; }
HOSTKEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI$(printf 'M%.0s' $(seq 43))"
OPEN=70001 LISTED=70002 LISTED_ZEROS=0070002 LISTED_TOO=70003
ticket() {
    mkdir -p "$1/.himmel/state" && printf '%s\n' "$LISTED $LISTED_TOO" >"$1/.himmel/state/never-boat" && git -C "$WT" checkout -q -b "fix/himmel-$OPEN-made-up" || exit 1
}
stand_in_pools() {
    own_anchor
    STUB="$CASE/home/stub"
    mkdir -p "$STUB" && : >"$STUB/google.calls" && : >"$STUB/boat.calls" || exit 1
    ticket "$CASE/home"
    cp "$ANCHOR/scripts/vm/google/google-pool.sh" "$ANCHOR/scripts/vm/google/google-pool.sh.real" || exit 1
    for pool in google/google boat/boat; do cp "$WORK/pool" "$ANCHOR/scripts/vm/$pool-pool.sh" && cp "$WORK/answer" "$ANCHOR/scripts/vm/$pool-pool.sh.answer" || exit 1; done
    [ "$#" = 0 ] || swap "$CLIENT" "$@"
    publish "$CASE_NAME"
}
short_waits() {
    swap "$CLIENT" 'sleep "$((until - SECONDS < 60 ? until - SECONDS : 60))"' 'SECONDS=$until'
    publish "$CASE_NAME"
}
answer_here() {
    local kind name sign
    rm -rf "$CASE/sent" "$CASE/judged" && mkdir "$CASE/sent" || exit 1
    while IFS=$'\t' read -r kind name; do
        case "$kind:$name" in js:*vitest*) sign=vitest ;; js:*bun*) sign=bun ;; js:*/test-plain.mjs) sign=script ;; js:*) sign=node ;; *) sign="" ;; esac
        printf '%s\t%s%s\n' "$kind" "$name" "${sign:+$'\t'$sign}"
    done <"$CASE/jobs" >"$CASE/sent/jobs"
    printf '%s=%s\n' nonce 11112222333344445555666677778888 head "$BASE" tree "$BASE" >"$CASE/sent/meta"
    printf '%s\n' "$1" >"$CASE/here.edit"
    "$WORK/answer" "$CASE/sent" "$CASE/here" >"$CASE/answer" || exit 1
    OUT="$CASE/judged"
    client judge --sent "$CASE/sent" --answer "$CASE/answer" --out "$OUT"
}

case_place() {
    local value
    for value in google boat-google boat; do
        echo '{"policy":{"PREPUBLISH_OFFBOX":"'"$value"'"}}' >"$CASE/home/.himmel/config.json"
        client place
        check "place: $value" test "$rc $(cat "$CASE/stdout")" = "0 $value"
    done
    for value in '{"policy":{"PREPUBLISH_OFFBOX":"yes"}}' '{"PREPUBLISH_OFFBOX":"google"}' '{"policy"' ''; do
        printf '%s' "$value" >"$CASE/home/.himmel/config.json"
        client place
        check "place: nothing for ${value:-an empty file}" test "$rc" = 0 -a ! -s "$CASE/stdout" -a ! -s "$CASE/err"
    done
    echo '{"policy":{"PREPUBLISH_OFFBOX":"google"}}' >"$CASE/real.json"
    rm "$CASE/home/.himmel/config.json" && ln -s "$CASE/real.json" "$CASE/home/.himmel/config.json"
    client place
    check "place: nothing for a linked file" test "$rc" = 0 -a ! -s "$CASE/stdout"
}
case_account_setting() {
    local value
    for value in google boat-google; do
        mkdir -p "$CASE/moved/.himmel"
        echo '{"policy":{"PREPUBLISH_OFFBOX":"'"$value"'"}}' >"$CASE/moved/.himmel/config.json"
        (cd "$WT" && in_env env HOME="$CASE/moved" "$CLIENT_BASH" "$CLIENT" place) >"$CASE/stdout" 2>"$CASE/err"
        check "account-setting: $value only in a moved home counts for nothing" test ! -s "$CASE/stdout"
        cp "$CASE/moved/.himmel/config.json" "$CASE/home/.himmel/config.json"
        (cd "$WT" && in_env env HOME="$CASE/moved" "$CLIENT_BASH" "$CLIENT" place) >"$CASE/stdout" 2>"$CASE/err"
        check "account-setting: control: $value in both counts" test "$(cat "$CASE/stdout")" = "$value"
        echo '{"policy":{"PREPUBLISH_OFFBOX":"boat"}}' >"$CASE/home/.himmel/config.json"
    done
}
case_broken_logs() {
    local row edit reason
    jobs_are ok ok2 good.test.mjs bad.test.mjs commands
    answer_here ''
    check "broken-logs: control: a whole answer passes" test "$rc $(cut -f 2 "$OUT/verdicts" | sort | uniq -c | tr -s ' ')" = "0  5 pass"
    while IFS='|' read -r reason edit; do
        for row in js commands shell; do
            case "$row" in js) name=good.test.mjs ;; commands) name=commands ;; shell) name=ok ;; esac
            answer_here "broken=$row; $edit"
            check "broken-logs: $row: $reason" says "$name" red 125 "$reason"
            [ "$row" = js ] && name=commands || name=good.test.mjs
            check "broken-logs: $row: $reason: a good neighbour passes" says "$name" pass 0
        done
    done <<'EDITS'
no log|filter="del(.jobs[] | select(.kind == \"$broken\"))"
cut off|last() { [ "$1" = "$broken" ] || printf "\nOFFBOX-END %s 0\n" "$nonce"; }
cut off|first() { [ "$1" = "$broken" ] || printf "OFFBOX-LOG %s %s %s %s\n" "$nonce" "$head" "$1" "$2"; }
another head|first() { if [ "$1" = "$broken" ]; then other=$(echo "$head" | tr 0-9a-f 1-9a-f0); else other=$head; fi; printf "OFFBOX-LOG %s %s %s %s\n" "$nonce" "$other" "$1" "$2"; }
cut off|first() { if [ "$1" = "$broken" ]; then other=9999; else other=$nonce; fi; printf "OFFBOX-LOG %s %s %s %s\n" "$other" "$head" "$1" "$2"; }
twice|filter=".jobs |= . + map(select(.kind == \"$broken\"))"
not readable|filter="(.jobs[] | select(.kind == \"$broken\") | .log) = \"AAAA\""
EDITS
    answer_here 'nonce=9999'
    check "broken-logs: the answer of another run is no result" nothing 75 "the result belongs to another run"
    answer_here 'filter=".after = \"0\" | .changed = [\"helper.txt\"]"'
    check "broken-logs: a changed checkout makes every job red" test "$(cut -f 2,5 "$OUT/verdicts" | sort -u)" = "red	the checkout there was not the head's tree: helper.txt"
}
case_suite_missing() {
    jobs_are ok ok2 commands
    answer_here 'line_of() { [ "$1" = scripts/t/test-ok.sh ] || echo "[PASS] $1 (1s)"; }'
    check "suite-missing: it is red" says ok red 125 "no line of the log names it"
    check "suite-missing: its neighbour passes" says ok2 pass 0
}
case_code_against_log() {
    jobs_are ok ok2 good.test.mjs good-bun.test.ts good-vitest.test.ts commands
    answer_here 'line_of() { if [ "$1" = scripts/t/test-ok.sh ]; then echo "[FAIL] $1 (rc=7, 1s)"; else echo "[PASS] $1 (1s)"; fi; }'
    check "code-against-log: exit 0 with a [FAIL]" says ok red 7
    check "code-against-log: its neighbour passes" says ok2 pass 0
    answer_here 'manifest() { suites | sed "s/^/ran 0 /; s/ran 0 \(.*ok2\)/ran 1 \1/"; }'
    check "code-against-log: [PASS] with ran 1" says ok2 red 125 "the log and the list of finished suites disagree"
    answer_here 'manifest() { suites | sed 1d | sed "s/^/ran 0 /"; }'
    check "code-against-log: [PASS] without a row" says ok red 125 "the log and the list of finished suites disagree"
    answer_here 'code() { [ "$1" != shell ] && echo 0 || echo 3; }'
    check "code-against-log: a runner that ended with 3" says ok red 125 "the runner ended with exit 3"
    answer_here 'code() { [ "$1" != shell ] && echo 0 || echo 1; }'
    for name in ok ok2; do check "code-against-log: a runner that ended with 1 and only passes: $name" says "$name" red 125 "the runner ended with exit 1, and no suite line says why"; done
    answer_here 'code() { [ "$1" != shell ] && echo 0 || echo 1; }
line_of() { if [ "$1" = scripts/t/test-ok.sh ]; then echo "[FAIL] $1 (rc=7, 1s)"; else echo "[PASS] $1 (1s)"; fi; }'
    check "code-against-log: a runner that ended with 1 because of a [FAIL]" says ok red 7
    check "code-against-log: then the neighbour passes" says ok2 pass 0
    answer_here 'code() { [ "$1" = js ] && echo 1 || echo 0; }'
    check "code-against-log: a js file with exit 1" says good.test.mjs red 1
    answer_here 'body() { printf "# fail 1\n 1 fail\n      Tests  1 failed | 1 passed (2)\nOFFBOX-NODE ended /there/%s\nRan 2 tests across 1 file. [1ms]\n" "$2"; }'
    for name in good.test.mjs good-bun.test.ts good-vitest.test.ts; do
        check "code-against-log: exit 0 and a counted failure: $name" says "$name" red 125 "exit 0, but a summary line counts a failure"
    done
    answer_here 'body() { printf "ok   one\nFAIL two\n"; }'
    check "code-against-log: documented commands with exit 0 and a FAIL line" says commands red 125 "exit 0, but the log has a FAIL line"
}
case_plain_script_sign() {
    stand_in_pools
    left_out_on
    jobs_are test-plain.mjs test-cases.mjs good.test.mjs good-bun.test.ts
    ask boat
    check "plain-script-sign: only a plain script is sent without a runner" test "$(cut -f 3 "$STUB/sent/jobs" | paste -sd ' ' -)" = "script node node bun"
    check "plain-script-sign: its exit 0 is a pass" says test-plain.mjs pass 0
    answer_here 'body() { printf "# pass 1\n# fail 1\n"; }'
    check "plain-script-sign: its exit 0 with a counted failure is red" says test-plain.mjs red 125 "exit 0, but a summary line counts a failure"
}
case_stopped_early_signs() {
    jobs_are good.test.mjs good-bun.test.ts good-vitest.test.ts
    answer_here 'body() { printf "# pass 1\n# fail 0\nOFFBOX-NODE ended /there/scripts/t/other.test.mjs\n 1 pass\n"; }'
    for name in good.test.mjs good-bun.test.ts good-vitest.test.ts; do check "stopped-early-signs: only the line of another file: $name" says "$name" red 125 "stopped early"; done
    answer_here 'body() { printf "OFFBOX-NODE ended /there/%s\nOFFBOX-NODE ended /there/%s\nRan 1 test across 1 file. [1ms]\nRan 1 test across 1 file. [1ms]\n" "$2" "$2"; }'
    for name in good.test.mjs good-bun.test.ts; do check "stopped-early-signs: the line twice: $name" says "$name" red 125 "stopped early"; done
    answer_here 'body() { printf "# skipped 1\nOFFBOX-NODE ended /there/%s\n 1 skip\nRan 2 tests across 1 file. [1ms]\n      Tests  1 passed | 1 skipped (2)\n" "$2"; }'
    for name in good.test.mjs good-bun.test.ts good-vitest.test.ts; do check "stopped-early-signs: a pass with a skipped case: $name" says "$name" pass 0 "skipped cases"; done
    answer_here 'body() { printf "      Tests  1 passed (3)\n"; }'
    check "stopped-early-signs: fewer cases than the total" says good-vitest.test.ts red 125 "stopped early"
    answer_here 'body() { printf "      Tests  1 passed | 1 skipped (3)\n"; }'
    check "stopped-early-signs: fewer cases than the total, one skipped" says good-vitest.test.ts red 125 "stopped early"
    answer_here 'body() { printf "      Tests  1 passed | 1 skipped | 2 todo | 1 expected fail (5)\n"; }'
    check "stopped-early-signs: every kind of case adds up" says good-vitest.test.ts pass 0 "skipped cases"
}
case_js_logs() {
    local T=marketplace/plugins/luna-mcp/tests
    jobs_are audit.test.ts
    answer_here 'body() { printf "OFFBOX-NODE ended /there/marketplace/plugins/luna-mcp/dist/tests/audit.test.js\nℹ pass 7\nℹ fail 0\n"; }'
    check "js-logs: the built file of this suite" says audit.test.ts pass 0
    answer_here 'body() { printf "OFFBOX-NODE ended /there/marketplace/plugins/other/dist/tests/audit.test.js\nℹ pass 7\nℹ fail 0\n"; }'
    check "js-logs: the same name in another package" says audit.test.ts red 125 "stopped early"
    T=scripts/t
    jobs_are good-vitest.test.ts
    answer_here 'body() { printf "\033[2m      Tests \033[22m \033[1m\033[32m39 passed\033[39m\033[22m\033[90m (39)\033[39m\n"; }'
    check "js-logs: a coloured total" says good-vitest.test.ts pass 0
    answer_here 'body() { printf "\033[2m      Tests \033[22m \033[31m1 failed\033[39m | \033[32m38 passed\033[39m (39)\n"; }'
    check "js-logs: a coloured failure" says good-vitest.test.ts red 125 "exit 0, but a summary line counts a failure"
}
case_commands_end() {
    local label line
    jobs_are ok commands
    while IFS='|' read -r label line; do
        answer_here "body_was=\$(declare -f body)
eval \"said_\$body_was\"
body() { if [ \"\$1\" = commands ]; then printf 'ok   one command\n$line'; else said_body \"\$@\"; fi; }"
        check "commands-end: $label" says commands red 125 "stopped early"
        check "commands-end: $label: the neighbour passes" says ok pass 0
    done <<'LINES'
no closing line|
another line that begins alike|OK documented commands: rows matching x pass\n
no row|OK documented commands: 0 rows, every row passes the chain\n
the closing line twice|OK documented commands: 2 rows, x\nOK documented commands: 2 rows, x\n
LINES
    answer_here ''
    check "commands-end: control: one closing line" says commands pass 0
}
case_log_too_large() {
    own_anchor
    swap "$CLIENT" 'LOG_BYTES_MOST=100000000' 'LOG_BYTES_MOST=2000'
    jobs_are ok good.test.mjs commands
    answer_here 'body_was=$(declare -f body)
eval "said_$body_was"
body() { [ "$1" != js ] || seq 1000; said_body "$@"; }'
    check "log-too-large: it is red" says good.test.mjs red 125 "cut off"
    check "log-too-large: the size is named" grep -qxF "pr-check-offbox: the log of $T/good.test.mjs is larger than 2000 bytes, so it counts as cut off" "$CASE/err"
    for name in ok commands; do check "log-too-large: $name passes" says "$name" pass 0; done
    jobs_are fast commands
    answer_here 'body_was=$(declare -f body)
eval "said_$body_was"
body() { if [ "$1" = fast ]; then printf "OFFBOX-FAST roots %s\nOFFBOX-FAST record %s\n" "$(printf "top\t/there\n" | pack)" "$(printf "status\tcomplete\n%03000d\n" 0 | pack)"; else said_body "$@"; fi; }'
    check "log-too-large: a file of the fast record" says fast red 125 "not readable"
    check "log-too-large: a file of the fast record: nothing is kept" test ! -e "$OUT/fast"
    check "log-too-large: its neighbour passes" says commands pass 0
    jobs_are ok commands
    answer_here 'manifest() { local ran; ran=$(suites | sed "s/^/ran 0 /"); printf "%s\n%0$((1999 - ${#ran}))d\n%0100d\n" "$ran" 0 0; }'
    check "log-too-large: the list of finished suites" says ok red 125 "the list of finished suites is not readable"
    check "log-too-large: the list of finished suites: nothing of it is kept" test ! -s "$OUT/manifest"
    check "log-too-large: the list's neighbour passes" says commands pass 0
    answer_here 'filter=".files.manifest = \"AAAA\""'
    check "log-too-large: a list that can't be unpacked" says ok red 125 "the list of finished suites is not readable"
    check "log-too-large: a list that can't be unpacked: nothing older is taken" test ! -s "$OUT/manifest"
    answer_here ''
    check "log-too-large: control: a small list" says ok pass 0
}
case_skips() {
    jobs_are daily ok
    answer_here 'line_of() { case "$1" in *daily*) echo "[SKIP] $1 — it runs once a day" ;; *) echo "[PASS] $1 (1s)" ;; esac; }
manifest() { echo "skip scripts/t/test-daily.sh"; echo "ran 0 scripts/t/test-ok.sh"; }'
    check "skips: a whole suite with the row's reason" says daily skip 0 "it runs once a day"
    answer_here 'line_of() { case "$1" in *daily*) echo "[SKIP] $1 — no tool" ;; *) echo "[PASS] $1 (1s)" ;; esac; }
manifest() { echo "skip scripts/t/test-daily.sh"; echo "ran 0 scripts/t/test-ok.sh"; }'
    check "skips: with another reason it is red" says daily red 125 "it was skipped there: no tool"
    answer_here 'line_of() { echo "[SKIP] $1 — it runs once a day"; }
manifest() { echo "skip scripts/t/test-daily.sh"; echo "skip scripts/t/test-ok.sh"; }'
    check "skips: a reason of another suite is red" says ok red 125 "it was skipped there: it runs once a day"
    answer_here 'body() { suites | while read -r suite; do line_of "$suite"; done; printf "== Summary ==\n PASS: 2\n skipped=1 deferred=0\n"; }
skips() { echo scripts/t/test-ok.sh; }'
    check "skips: a pass with a skipped case" says ok pass 0 "skipped cases"
}
case_second_try() {
    jobs_are ok ok2
    answer_here 'line_of() { case "$1" in *ok.sh) echo "[FLAKE] $1 passed at the second try" ;; *) echo "[PASS] $1 (1s)" ;; esac; }'
    check "second-try: a pass at the second try is red" says ok red 125 "it passed only at the second try"
    check "second-try: its neighbour passes" says ok2 pass 0
    answer_here 'line_of() { case "$1" in *ok.sh) echo "[FLAKE] $1 passed at the second try" ;; esac; echo "[PASS] $1 (1s)"; }'
    check "second-try: also with a [PASS] beside it" says ok red 125 "it passed only at the second try"
    check "second-try: then its neighbour passes too" says ok2 pass 0
}
case_fast_record() {
    jobs_are fast commands
    answer_here 'code() { [ "$1" = fast ] && echo 1 || echo 0; }'
    check "fast-record: exit 1 is red, whatever the rows say" says fast red 1
    answer_here 'body() { if [ "$1" = fast ]; then printf "OFFBOX-FAST roots %s\nOFFBOX-FAST record %s\n" "$(echo x | pack)" "$(printf "status\tinvalid\n" | pack)"; else echo ok; fi; }'
    check "fast-record: a record that is not whole is red" says fast red 125 "exit 0, but its record is not complete or partial"
    answer_here 'body() { if [ "$1" = fast ]; then printf "OFFBOX-FAST ../roots %s\n" "$(echo x | pack)"; else echo ok; fi; }'
    check "fast-record: a file outside the folder is red" says fast red 125 "not readable"
}
case_limit_cut() {
    jobs_are ok ok2 good.test.mjs commands
    answer_here 'cut=true
line_of() { case "$1" in *ok.sh) echo "[PASS] $1 (1s)" ;; esac; }
manifest() { echo "ran 0 scripts/t/test-ok.sh"; echo "unrun scripts/t/test-ok2.sh"; }
last() { [ "$1" = js ] || printf "\nOFFBOX-END %s 0\n" "$nonce"; }
filter="del(.jobs[] | select(.kind == \"commands\"))"'
    check "limit-cut: a finished suite passes" says ok pass 0
    check "limit-cut: a suite that did not start" says ok2 cut - "not finished before the limit"
    check "limit-cut: a file that was cut" says good.test.mjs cut - "not finished before the limit"
    check "limit-cut: a job that did not start" says commands cut - "not finished before the limit"
    jobs_are ok ok2 dark slow flake skip
    answer_here 'cut=true
body() { [ "$1" = shell ] || return 0; echo "[PASS] scripts/t/test-ok.sh (1s)"; echo "[FAIL] scripts/t/test-ok2.sh (rc=1, 3s)"; echo "[FAIL] scripts/t/test-dark.sh (rc=137, 2s)"; printf "a line cut in the mid\nOFFBOX-OVER %s\n" "$nonce"; echo "[FAIL] scripts/t/test-slow.sh (rc=137, 9s)"; }
manifest() { echo "ran 0 scripts/t/test-ok.sh"; echo "ran 1 scripts/t/test-ok2.sh"; echo "ran 137 scripts/t/test-dark.sh"; echo "ran 4 scripts/t/test-flake.sh"; echo "ran 137 scripts/t/test-slow.sh"; }
last() { :; }'
    check "limit-cut: in a log cut in the middle the finished suite passes" says ok pass 0
    check "limit-cut: there a suite that failed before the cut is red" says ok2 red 1
    check "limit-cut: there a suite ended by the limit itself has no result" says slow cut - "not finished before the limit"
    check "limit-cut: there a suite killed before the limit is red" says dark red 137
    check "limit-cut: there a failure that only the list names is red" says flake red 4
    check "limit-cut: there a suite without a line has no result" says skip cut - "not finished before the limit"
    answer_here 'cut=true
first() { printf "OFFBOX-LOG %s %s %s %s\n" 9999 "$head" "$1" "$2"; }
last() { :; }'
    check "limit-cut: a cut log of another run gives no pass" says ok cut - "not finished before the limit"
}
case_order() {
    local order
    stand_in_pools 'BOAT_RUN_SECS=""' 'BOAT_RUN_SECS="3000"'
    jobs_are ok good.test.mjs fast commands
    ask google
    check "order: google asks Google" ran_at google
    check "order: google asks only Google" asked 1 0
    check "order: every job passes" test "$(cut -f 2 "$OUT/verdicts" | sort -u) $(wc -l <"$OUT/verdicts" | tr -d ' ')" = "pass 4"
    ask boat-google
    check "order: boat-google asks Boat" ran_at boat
    check "order: boat-google asks only Boat" asked 1 1
    check "order: Boat gets its own pool, the day limit of vm.places and the measured time" grep -q '^run --billed --pool prepublish-google --max-sandboxes 100 --max-starts-per-day place.*--timeout 3000 --wait-secs 1[12][0-9][0-9] ' "$STUB/boat.calls"
    check "order: Google gets 4200 and at most 1200 of waiting" grep -q '^run --timeout 4200 --wait-secs 1[12][0-9][0-9] ' "$STUB/google.calls"
    check "order: the pools get three variables" test "$(grep -vE '^(PWD|SHLVL|_|OLDPWD)=' "$STUB/boat.env" | cut -d = -f 1 | tr '\n' ' ')" = "HOME LANG PATH "
    local -a seams=(${SEAMS[@]+"${SEAMS[@]}"})
    SEAMS=(${seams[@]+"${seams[@]}"} GUARD_CHANGE=open)
    ask boat-google
    SEAMS=(${seams[@]+"${seams[@]}"})
    check "order: the caller's word reaches Boat's pool" grep -qx GUARD_CHANGE=open "$STUB/boat.env"
    check "order: the audit line names place and machine" audit_is '[.mode, .place, .machine, .outcome] | join(" ")' "all boat bx_1 finished"
    ask google --google-hostkey "$HOSTKEY"
    check "order: at Google also its address" audit_is '[.place, .machine, .address] | join(" ")' "google g1 203.0.113.1"
    check "order: the host key of the call goes on" grep -qF -- " --google-hostkey $HOSTKEY " <(tail -n 1 "$STUB/google.calls")
    printf '%s\n' '0 125 start refused: gitleaks hit or scan failed\ngoogle-pool: a later line' >"$STUB/google.does"
    printf '%s\n' '0 125 start refused: gitleaks hit or scan failed\nboat-pool: a later line' >"$STUB/boat.does"
    for order in google boat-google; do
        : >"$STUB/google.calls" && : >"$STUB/boat.calls"
        ask "$order"
        check "order: $order: a no of the scan is the answer" nothing 75 "start refused: gitleaks hit or scan failed"
        check "order: $order: a no of the scan ends the check" test "$(cat "$STUB/google.calls" "$STUB/boat.calls" | wc -l | tr -d ' ')" = 1
    done
    : >"$STUB/boat.calls"
    LIST=(ok)
    offbox
    check "order: one list of suites: a no of the scan is the answer" refused "start refused: gitleaks hit or scan failed"
    rm "$STUB/google.does" "$STUB/boat.does"
}
only_google() {
    check "$1: Google's result counts" ran_at google
    check "$1: Boat isn't asked, also not about its hours" test ! -s "$STUB/boat.calls" -a ! -e "$STUB/boat.status"
    check "$1: Google has the whole waiting time" grep -qE -- '--wait-secs 2(3[0-9][0-9]|400) ' <(tail -n 1 "$STUB/google.calls")
    check "$1: it is said" grep -qxF "OFFBOX not run at boat: $2" "$CASE/err"
    check "$1: no number of the list is named" test -z "$(grep -rlE '(^|[^[:alnum:]]|\\[bfnrt])0*7000[23]([^[:alnum:]]|$)' "$CASE/stdout" "$CASE/err" "$OUT" "$WT/.git/offbox-runs.jsonl")"
}
case_listed() {
    local order never="this change may not go to Boat" list="$CASE/home/.himmel/state/never-boat"
    stand_in_pools
    swap "$CLIENT" 'BOAT_RUN_SECS=""' 'BOAT_RUN_SECS="3000"'
    publish "$CASE_NAME"
    jobs_are ok commands
    for order in google boat-google; do
        git -C "$WT" checkout -q -B "fix/70003-made-up"
        write note.txt "branch $order"
        ask "$order"
        only_google "listed: $order: no ticket's name in it" "$never: its ticket can't be told"
        git -C "$WT" checkout -q -B "fix/HIMMEL-$LISTED_TOO-made-up"
        ask "$order"
        only_google "listed: $order: only the branch" "$never"
        git -C "$WT" checkout -q -B "fix/himmel-$OPEN"
        git_as -C "$WT" commit -q --allow-empty -m "fix: [HIMMEL-$LISTED] made up"
        ask "$order"
        only_google "listed: $order: only a commit's subject" "$never"
        echo "0 125 no machine of Google is left" >"$STUB/google.does" && : >"$STUB/google.calls"
        ask "$order"
        check "listed: $order: no result at Google" nothing 75 "no result from a test machine (google: no machine of Google is left; boat: $never)"
        echo "0 75 every machine of Google is busy" >"$STUB/google.does" && : >"$STUB/google.calls"
        ask "$order"
        check "listed: $order: Google only busy" nothing 76 "no result from a test machine (google: only busy; boat: $never)"
        check "listed: $order: still no call to Boat" test ! -s "$STUB/boat.calls" -a ! -e "$STUB/boat.status"
        rm "$STUB/google.does"
        git_as -C "$WT" commit -q --amend --allow-empty -m "fix: made up"
        ask "$order"
        check "listed: $order: control: neither names it" says ok pass 0
        rm -f "$STUB/boat.status" && : >"$STUB/boat.calls"
    done
    git -C "$WT" checkout -q --detach
    ask boat-google
    only_google "listed: on no branch" "$never: its ticket can't be told"
    git -C "$WT" checkout -q "fix/himmel-$OPEN"
    RUNS=$((RUNS + 1)) OUT="$CASE/out$RUNS"
    client run --mode all --order boat-google --base "$BASE" --head "$(git -C "$WT" rev-parse HEAD~1)" --jobs-file "$CASE/jobs" --jobs 2 --js-jobs 2 --out "$OUT"
    only_google "listed: a checkout at another head" "$never: its ticket can't be told"
    git -C "$WT" checkout -q -B "made-up"
    ask boat-google
    only_google "listed: no ticket" "$never: its ticket can't be told"
    git -C "$WT" checkout -q -B "fix/himmel-$LISTED"
    ask boat-google --boat-secs 3000
    only_google "listed: a value for one run" "$never"
    git -C "$WT" checkout -q -B "fix/himmel-$LISTED_ZEROS"
    ask boat-google
    only_google "listed: zeros before the change's number" "$never"
    echo "$LISTED_ZEROS" >"$list"
    git -C "$WT" checkout -q -B "fix/himmel-$LISTED"
    ask boat-google
    only_google "listed: zeros before the list's number" "$never"
    printf '7000 700011\n0001\n' >"$list"
    git -C "$WT" checkout -q -B "fix/himmel-$OPEN"
    for order in google boat-google; do
        echo "0 125 no machine of Google is left" >"$STUB/google.does" && : >"$STUB/google.calls"
        ask "$order"
        check "not-listed: $order: a number that only contains it" ran_at boat
    done
}
case_list_broken() {
    local order what why list="$CASE/home/.himmel/state/never-boat"
    stand_in_pools 'BOAT_RUN_SECS=""' 'BOAT_RUN_SECS="3000"'
    jobs_are ok
    for order in google boat-google; do
        for what in missing unreadable empty word other-code nothing no-number; do
            rm -rf "$list" "$STUB/never-boat"
            case "$what" in
                other-code) why="cannot be read" && echo "echo 70002; exit 3" >"$STUB/never-boat" ;;
                nothing) why="cannot be read" && echo "exit 0" >"$STUB/never-boat" ;;
                no-number) why="cannot be read" && echo "echo made-up" >"$STUB/never-boat" ;;
                missing) why="is missing" ;;
                unreadable) why="cannot be read" && mkdir "$list" ;;
                empty) why="is empty" && : >"$list" ;;
                word) why="holds something other than numbers" && echo "70002 made-up 70003" >"$list" ;;
            esac
            rm -f "$STUB/google.does" && : >"$STUB/google.calls"
            ask "$order"
            only_google "list-broken: $order: $what" "Boat is closed: the never-to-Boat list $why"
            echo "0 125 no machine of Google is left" >"$STUB/google.does" && : >"$STUB/google.calls"
            ask "$order"
            check "list-broken: $order: $what: Google down" nothing 75 "no result from a test machine (google: no machine of Google is left; boat: Boat is closed: the never-to-Boat list $why)"
            check "list-broken: $order: $what: no call to Boat" test ! -s "$STUB/boat.calls" -a ! -e "$STUB/boat.status"
        done
    done
}
case_change_over() {
    local why order first second
    stand_in_pools 'BOAT_RUN_SECS=""' 'BOAT_RUN_SECS="3000"'
    jobs_are ok commands
    for order in google boat-google; do
        case "$order" in google) first=google second=boat ;; *) first=boat second=google ;; esac
        for why in "0 125 no machine is left" "0 90 tcl-expect is not the pinned package" "0 255 lost" half half141; do
            : >"$STUB/google.calls" && : >"$STUB/boat.calls" && rm -f "$STUB"/*.does && echo "$why" >"$STUB/$first.does"
            echo 'line_of() { echo "[FAIL] $1 (rc=7, 1s)"; }' >"$STUB/$first.edit"
            ask "$order"
            rm "$STUB/$first.edit"
            check "change-over: $order: $why: the second place counts" ran_at "$second"
            check "change-over: $order: $why: the first one's output is not judged" says ok pass 0
            check "change-over: $order: $why: it is said" grep -q "^OFFBOX not run at $first: " "$CASE/err"
            check "change-over: $order: $why: it has as much waiting time" grep -qE -- '--wait-secs 2(3[0-9][0-9]|400) ' "$STUB/$second.calls"
        done
        echo 'line_of() { echo "[FAIL] $1 (rc=7, 1s)"; }' >"$STUB/$first.edit"
        for why in answer answer141; do
            : >"$STUB/google.calls" && : >"$STUB/boat.calls" && rm -f "$STUB"/*.does && echo "$why" >"$STUB/$first.does"
            ask "$order"
            check "change-over: $order: $why: a whole answer counts" ran_at "$first"
            check "change-over: $order: $why: a red that counts is final" says ok red 7
            check "change-over: $order: $why: the second place is not asked" test ! -s "$STUB/$second.calls"
        done
        rm "$STUB/$first.edit" && rm -f "$STUB"/*.does && : >"$STUB/google.calls" && : >"$STUB/boat.calls"
        echo "0 125 no machine is left" | tee "$STUB/google.does" >"$STUB/boat.does"
        ask "$order"
        check "change-over: $order: neither" nothing 75 "no result from a test machine ($first: no machine is left; $second: no machine is left)"
    done
    rm -f "$STUB"/*.does && echo answer91 >"$STUB/google.does" && : >"$STUB/google.calls"
    ask google
    check "change-over: an answer from a machine that is not clean afterwards counts" ran_at google
}
case_late_loss() {
    stand_in_pools '[ "$rc" != 0 ] || break' '[ "$rc" != 0 ] || break; SECONDS=2401'
    jobs_are ok
    echo "0 255 lost" >"$STUB/google.does"
    ask google
    check "late-loss: too little time for the second place" nothing 75 "no result from a test machine (google: the run ended with exit 255; too little time is left for boat)"
    check "late-loss: Boat is not asked" asked 1 0
}
kept_at() { sed -n 's/^OFFBOX the run on .* has no result, \(its output is kept in .*\)/\1/p' "$CASE/err" | tail -n 1; }
kept_raw() { ls -A "$CASE/home/.himmel/state/offbox-lost" 2>/dev/null; }
one_folder() { [ "$(kept_raw | wc -l | tr -d ' ')" = 1 ] && grep -qxE "$1" <<<"$(kept_raw)"; }
again() { rm -rf "$CASE/home/.himmel/state/offbox-lost" && : >"$STUB/boat.calls" && ask "${1:-boat}"; }
no_result() { nothing 75 "no result from a test machine (boat: $1, $(kept_at), $2)"; }
stopped_at() {
    local pid
    rm -rf "$CASE/home/.himmel/state/offbox-lost" && : >"$STUB/boat.calls" && RUNS=$((RUNS + 1)) OUT="$CASE/stopped$RUNS"
    (cd "$WT" && exec env -i PATH="$CASE/bin:$PATH" HOME="$CASE/home" TMPDIR="$CASE/tmp" HIMMEL_REPO="$ANCHOR" OFFBOX_TEST_HOME="$CASE/home" "$CLIENT_BASH" "$CLIENT" run --mode all --order boat \
        --base "$BASE" --head "$(git rev-parse HEAD)" --jobs-file "$CASE/jobs" --jobs 1 --js-jobs 1 --out "$OUT") >"$CASE/stdout" 2>"$CASE/err" &
    pid=$!
    for _ in $(seq 300); do [ ! -e "$1" ] || break; sleep 0.1; done
    kill -TERM "$pid"
    wait "$pid"
    rc=$?
}
case_raw_kept() {
    local lost="$CASE/home/.himmel/state/offbox-lost" started='started bx_9 (slot s9)' none='no line of it says why' at n
    stand_in_pools
    left_out_on
    jobs_are ok
    printf '0 1 %s\\nthe line went dead\n' "$started" >"$STUB/boat.does"
    printf '{"stdout":"","stderr":"","exitCode":1}\n' >"$STUB/boat.prints"
    ask boat
    check "raw-kept: the last line of the pool is the reason" no_result "the run ended with exit 1" "its last line: the line went dead"
    at=$(kept_raw)
    check "raw-kept: one folder, named after the machine" one_folder '[0-9]{8}T[0-9]{6}Z-bx_9-[0-9]+'
    check "raw-kept: the output is whole" cmp "$STUB/boat.prints" "$lost/$at/stdout"
    check "raw-kept: the error output is whole" grep -qx "the line went dead" "$lost/$at/stderr"
    check "raw-kept: only the account can read it" test -n "$(find "$lost/$at" -maxdepth 0 -perm 700)"
    check "raw-kept: the folder is named" grep -qxF "OFFBOX the run on bx_9 has no result, its output is kept in ~/.himmel/state/offbox-lost/$at" "$CASE/err"
    echo "0 1 $started" >"$STUB/boat.does"
    again
    check "raw-kept: a bare answer says nothing" no_result "the run ended with exit 1" "$none"
    printf 'OFFBOX1 0123 half' >"$STUB/boat.prints"
    again
    check "raw-kept: half a result line says nothing" no_result "the run ended with exit 1" "$none"
    printf '{"error":"made up"}\n' >"$STUB/boat.prints"
    again
    check "raw-kept: an answer of another form is shown" no_result "the run ended with exit 1" 'its last line: {"error":"made up"}'
    printf '{"type":"error","code":"E1","more":{"stderr":""}}\n' >"$STUB/boat.prints"
    again
    check "raw-kept: an error of another form is shown" no_result "the run ended with exit 1" 'its last line: {"type":"error","code":"E1","more":{"stderr":""}}'
    printf '{"exitCode":1}\n' >"$STUB/boat.prints"
    again
    check "raw-kept: a bare exit code says nothing" no_result "the run ended with exit 1" "$none"
    printf '{"exitCode":1,"stdoutTruncated":false,"stdout":"","stderr":""}\n' >"$STUB/boat.prints"
    again
    check "raw-kept: a bare answer in another order says nothing" no_result "the run ended with exit 1" "$none"
    printf '{"stdout":"a test line\\n","error":"made up"}\n' >"$STUB/boat.prints"
    again
    check "raw-kept: an error beside the output is shown, not the output" no_result "the run ended with exit 1" 'its last line: {"error":"made up"}'
    printf '{"error":"made up","stderr":"cleaning up\\n"}\n' >"$STUB/boat.prints"
    again
    check "raw-kept: an error beside the error output is shown, not the error output" no_result "the run ended with exit 1" 'its last line: {"error":"made up"}'
    printf '{"type":"error","data":"OFFBOX1 0123 half","message":"made up"}\n' >"$STUB/boat.prints"
    again
    check "raw-kept: an error is shown without the output in it" no_result "the run ended with exit 1" 'its last line: {"type":"error","message":"made up"}'
    printf '{"exitCode":1,"message":"made up"}\n' >"$STUB/boat.prints"
    again
    check "raw-kept: a message beside the exit code is shown" no_result "the run ended with exit 1" 'its last line: {"exitCode":1,"message":"made up"}'
    printf 'a line of text\n{"stdout":"","error":"made up"}\n' >"$STUB/boat.prints"
    again
    check "raw-kept: an error after a line of text is shown" no_result "the run ended with exit 1" 'its last line: {"error":"made up"}'
    for n in '{"stdout":"cut o' '{"error":"cut o'; do
        printf '{"stdout":"","error":"made up"}\n%s' "$n" >"$STUB/boat.prints"
        again
        check "raw-kept: an error before the cut $n is shown" no_result "the run ended with exit 1" 'its last line: {"error":"made up"}'
    done
    printf '{"error":"cut o' >"$STUB/boat.prints" && printf '0 1 %s\\ncleaning up\n' "$started" >"$STUB/boat.does"
    again
    check "raw-kept: a cut error is shown, not the error output" no_result "the run ended with exit 1" 'its last line: {"error":"cut o'
    echo "0 1 $started" >"$STUB/boat.does"
    for n in '{"stdout":"cut o' ' { "stdout" : "cut o' '{ "type" : "stdout", "data" : "cut o'; do
        printf %s "$n" >"$STUB/boat.prints"
        again
        check "raw-kept: a cut answer $n says nothing" no_result "the run ended with exit 1" "$none"
    done
    printf '{ "error" : "cut o' >"$STUB/boat.prints" && printf '0 1 %s\\ncleaning up\n' "$started" >"$STUB/boat.does"
    again
    check "raw-kept: a cut error with spaces is shown, not the error output" no_result "the run ended with exit 1" 'its last line: { "error" : "cut o'
    : >"$STUB/boat.prints" && printf '0 125 %s\\nboat-pool: provider=boat machine=bx_9 commit=none exit=125\n' "$started" >"$STUB/boat.does"
    again
    check "raw-kept: the pool's closing line is not a reason" no_result "the run ended with exit 125" "$none"
    printf '{"stdout":"","stderr":"offbox-guest: cannot look\\nlast\\n","exitCode":0}\n' >"$STUB/boat.prints" && echo "0 0 $started" >"$STUB/boat.does"
    again
    check "raw-kept: exit 0 without a result" no_result "it printed 0 result lines, not one" "its last line: last"
    echo "0 1 $started" >"$STUB/boat.does"
    again
    check "raw-kept: the keeper's own reason comes first" nothing 75 "no result from a test machine (boat: cannot look, $(kept_at))"
    { echo; head -c 6000000 /dev/zero | tr '\0' a; echo; head -c 6000000 /dev/zero | tr '\0' b; } | tee "$STUB/boat.errors" >"$STUB/boat.prints"
    again
    for n in stdout stderr; do
        at=$lost/$(kept_raw)/$n
        check "raw-kept: a large $n: both ends stay" test "$(sed -n 's/^\(a\)a*$/\1/p' "$at")$(tail -c 1 "$at")" = ab
        check "raw-kept: a large $n: what is left out is said" grep -qxE '\[20000[0-9]+ bytes are left out here\]' "$at"
        check "raw-kept: a large $n: its size" test "$(wc -c <"$at" | tr -d ' ')" -lt 10000100
    done
    rm "$STUB/boat.errors"
    : >"$STUB/boat.prints" && printf '0 125 %s\\nboat-pool: admission refused: remote-window-hour\n' "$started" >"$STUB/boat.does"
    again
    check "raw-kept: a machine was lost, then Boat is busy: only busy" nothing 76 "no result from a test machine (boat: only busy)"
    check "raw-kept: a machine was lost, then Boat is busy: the folder is named" grep -qxF "OFFBOX the run on bx_9 has no result, $(kept_at)" "$CASE/err"
    check "raw-kept: a machine was lost, then Boat is busy: the output is there" grep -qx "boat-pool: admission refused: remote-window-hour" "$lost/$(kept_raw)/stderr"
    printf '0 125 %s\\nboat-pool: admission refused: included-starts-used\n' "$started" >"$STUB/boat.does"
    again
    check "raw-kept: a machine was lost, then a limit: the folder follows the limit" nothing 75 "no result from a test machine (boat: admission refused: included-starts-used, the limit is the included starts of the Boat plan, $(kept_at))"
    printf '0 125 %s\\nboat-pool: instabox refused: barred ticket\n' "$started" >"$STUB/boat.does"
    again
    check "raw-kept: Boat's machine was lost, then InstaBox refuses: the folder is under Boat's name" nothing 75 "no result from a test machine (boat: $(kept_at); instabox: barred ticket; use the Mac)"
    printf '0 1 %s\\nboat-pool: the watcher stays in the scope of this session\n' "$started" >"$STUB/boat.does"
    again
    check "raw-kept: the line on the watcher is not a reason" no_result "the run ended with exit 1" "$none"
    : >"$STUB/boat.prints" && echo "0 2 cannot read or update the pool state" >"$STUB/boat.does"
    again
    check "raw-kept: without a machine nothing is kept" test ! -e "$lost"
    rm "$STUB/boat.does" "$STUB/boat.prints"
    printf '0 2 leased g1 203.0.113.1\\ngoogle-pool: g1 is gone\\ngoogle-pool: leased g2 203.0.113.2\\noffbox-guest: cannot look\n' >"$STUB/google.does" && : >"$STUB/google.calls" && echo "from g2" >"$STUB/google.prints"
    again google
    check "raw-kept: two machines in one call: one folder, named after the last" one_folder '[0-9TZ]+-g2-[0-9]+'
    check "raw-kept: two machines in one call: what the pool said of both is there" grep -qx "google-pool: g1 is gone" "$lost/$(kept_raw)/stderr"
    check "raw-kept: two machines in one call: the output is there" grep -qx "from g2" "$lost/$(kept_raw)/stdout"
    check "raw-kept: Google's exit 2: the reason" grep -qxF "OFFBOX not run at google: cannot look, $(kept_at)" "$CASE/err"
    rm "$STUB/google.does" "$STUB/google.prints" && printf 'google-pool: leased g0 203.0.113.9\ngoogle-pool: g0 is gone\n' >"$STUB/google.errors" && : >"$STUB/google.calls"
    again google
    check "raw-kept: two machines, the second has a result: it counts" ran_at google
    check "raw-kept: two machines, the second has a result: nothing is kept" test ! -e "$lost"
    rm "$STUB/google.errors"
    again
    check "raw-kept: control: a run with a result counts" ran_at boat
    check "raw-kept: a run with a result keeps nothing" test ! -e "$lost"
    printf '%s\n' '0 1 leased ../../g\033[1m 203.0.113.1' >"$STUB/google.does" && : >"$STUB/google.calls"
    again google
    check "raw-kept: a machine's name cannot lead out of the folder" one_folder '[0-9]{8}T[0-9]{6}Z-______g__1m-[0-9]+'
    echo hang >"$STUB/boat.does"
    stopped_at "$STUB/hangs"
    check "raw-kept: an interrupted run: exit 143" rc_is 143
    check "raw-kept: an interrupted run is kept" test "$(cat "$lost/$(kept_raw)/stdout")" = "so far"$'\n'"last words"
    check "raw-kept: an interrupted run names its folder" test "$(tail -n 1 "$CASE/err")" = "OFFBOX the run on bx_1 has no result, its output is kept in ~/.himmel/state/offbox-lost/$(kept_raw)"
    rm -rf "$lost"
    for n in $(seq 10 34); do mkdir -p "$lost/202601${n}T000000Z-bx_old-1" || exit 1; done
    mkdir "$lost/20260101T000000Z-notes" "$lost/20260101T000000Z-notes-1-copy" && : >"$lost/20260102T000000Z-bx_old-1"
    echo half1 >"$STUB/boat.does" && : >"$STUB/boat.calls"
    ask boat
    check "raw-kept: half an answer is kept too" grep -q OFFBOX1 "$lost/$(kept_raw | tail -n 1)/stdout"
    check "raw-kept: the newest 20 stay, and what is no folder of a run" test "$(kept_raw | wc -l | tr -d ' ') $(kept_raw | head -n 4 | tr '\n' ' ')" = "23 20260101T000000Z-notes 20260101T000000Z-notes-1-copy 20260102T000000Z-bx_old-1 20260116T000000Z-bx_old-1 "
    rm -rf "$lost"
    for n in $(seq 10 34); do mkdir -p "$lost/209901${n}T000000Z-bx_new-1" || exit 1; done
    : >"$STUB/boat.calls"
    ask boat
    check "raw-kept: a run that began before 20 kept ones keeps its own" grep -q OFFBOX1 "$lost/$(kept_raw | head -n 1)/stdout"
    rm -rf "$lost" && mkdir "$lost" && chmod 777 "$lost" && : >"$STUB/boat.calls"
    ask boat
    check "raw-kept: nothing is kept where others can write" nothing 75 "no result from a test machine (boat: the run ended with exit 1, its output could not be kept, $none)"
    check "raw-kept: where others can write, the folder stays as it is" test -n "$(find "$lost" -maxdepth 0 -perm 777)" -a -z "$(kept_raw)"
    rm -rf "$lost" && : >"$lost" && : >"$STUB/boat.calls"
    ask boat
    check "raw-kept: a folder that cannot be made is said" nothing 75 "no result from a test machine (boat: the run ended with exit 1, its output could not be kept, $none)"
    printf '{"stdout":"","stderr":"offbox-guest: cannot look\\n","exitCode":1}\n' >"$STUB/boat.prints" && echo "0 1 $started" >"$STUB/boat.does" && : >"$STUB/boat.calls"
    ask boat
    check "raw-kept: it is said after the keeper's own reason too" nothing 75 "no result from a test machine (boat: cannot look, its output could not be kept)"
    rm "$lost" && mkdir "$CASE/elsewhere" && ln -s "$CASE/elsewhere" "$lost" && : >"$STUB/boat.calls"
    ask boat
    check "raw-kept: nothing is kept behind a link" test -z "$(ls -A "$CASE/elsewhere")"
    swap "$CLIENT" 'sleep "$((until - SECONDS < 60 ? until - SECONDS : 60))"' 'sleep 1'
    publish "$CASE_NAME"
    rm "$STUB/boat.prints" && echo "0 125 no machine of Google is left" >"$STUB/google.does" && : >"$STUB/google.calls"
    printf '%s\n' "0 125 $started\\nboat-pool: admission refused: active-cap" answer >"$STUB/boat.does"
    again google
    check "raw-kept: a machine was lost, then the second try has a result: it counts" ran_at boat
    check "raw-kept: a machine was lost, then the second try has a result: two tries" asked 1 2
    check "raw-kept: a machine was lost, then the second try has a result: the first output is there" grep -qx "boat-pool: admission refused: active-cap" "$lost/$(kept_raw)/stderr"
}
case_raw_kept_patched() {
    local lost="$CASE/home/.himmel/state/offbox-lost" started='started bx_9 (slot s9)' none='no line of it says why' n taken at
    stand_in_pools
    left_out_on
    jobs_are ok
    swap "$CLIENT" '"$1") || return 1' '"$1") || return 1; [ -e "$home/stub/saves" ] || { : >"$home/stub/saves"; . "$home/stub/at-save" || return 1; }'
    swap "$CLIENT" 'mkdir -m 700 "$part"' 'mkdir -m 700 "$part" && { [ -e "$home/stub/makes" ] || { : >"$home/stub/makes"; sleep 3; }; }'
    swap "$CLIENT" 'part="$lost/.$name"' 'part="$lost/.$name"; [ ! -e "$home/stub/at-name" ] || . "$home/stub/at-name"'
    publish "$CASE_NAME"
    echo "0 1 $started" >"$STUB/boat.does" && echo whole >"$STUB/boat.prints"
    for n in makes saves; do
        if [ "$n" = makes ]; then echo : >"$STUB/at-save"; else echo 'sleep 3' >"$STUB/at-save" && rm "$STUB/saves"; fi
        stopped_at "$STUB/$n"
        check "raw-kept: stopped while it $n the folder: exit 143" rc_is 143
        check "raw-kept: stopped while it $n the folder: one folder" one_folder '[0-9TZ]+-bx_9-[0-9]+'
        check "raw-kept: stopped while it $n the folder: the output is whole" cmp "$STUB/boat.prints" "$lost/$(kept_raw)/stdout"
        check "raw-kept: stopped while it $n the folder: the error output is there" grep -qx "boat-pool: $started" "$lost/$(kept_raw)/stderr"
    done
    rm "$STUB/boat.prints"
    rm -rf "$lost"
    for n in $(seq 10 34); do mkdir -p "$lost/202601${n}T000000Z-bx_old-1" || exit 1; done
    echo false >"$STUB/at-save" && rm "$STUB/saves" && : >"$STUB/boat.calls"
    ask boat
    check "raw-kept: a save that fails is said" nothing 75 "no result from a test machine (boat: the run ended with exit 1, its output could not be kept, $none)"
    check "raw-kept: a save that fails deletes no other run" test "$(kept_raw | wc -l | tr -d ' ') $(kept_raw | head -n 1)" = "25 20260110T000000Z-bx_old-1"
    echo 'mkdir "$home/.himmel/state/offbox-lost/20990101T000000Z-bx_other-1"' >"$STUB/at-save" && rm "$STUB/saves" && : >"$STUB/boat.calls"
    ask boat
    check "raw-kept: another client saves at the same time: 20 stay" test "$(kept_raw | wc -l | tr -d ' ') $(kept_raw | tail -n 1)" = "20 20990101T000000Z-bx_other-1"
    true &
    n=$!
    wait "$n"
    rm -rf "$lost" && mkdir -p "$lost/.20250101T000000Z-bx_ended-$n"
    for n in $(seq 10 34); do mkdir "$lost/202601${n}T000000Z-bx_old-1" || exit 1; done
    printf '%s\n' 'ls "$home/.himmel/state/offbox-lost" >"$home/stub/seen"' 'at="$home/.himmel/state/offbox-lost/.20250101T000000Z-bx_live-'"$$"'"' 'mkdir "$at" && echo one >"$at/stdout" && echo two >"$at/stderr"' >"$STUB/at-save" && rm "$STUB/saves" && : >"$STUB/boat.calls"
    ask boat
    check "raw-kept: a save has no name yet while it is written" test "$(wc -l <"$STUB/seen" | tr -d ' ') $(tail -n 1 "$STUB/seen")" = "25 20260134T000000Z-bx_old-1"
    check "raw-kept: another client's unfinished save stays whole" test "$(cat "$lost/.20250101T000000Z-bx_live-$$/stdout") $(cat "$lost/.20250101T000000Z-bx_live-$$/stderr")" = "one two"
    check "raw-kept: an unfinished save of an ended client goes, and 20 stay" test "$(kept_raw | grep -c bx_ended) $(kept_raw | grep -vc '^[.]')" = "0 20"
    rm -rf "$lost"
    for n in $(seq 10 34); do mkdir -p "$lost/209901${n}T000000Z-bx_new-1" || exit 1; done
    sleep 1.1
    echo 'mkdir "$home/.himmel/state/offbox-lost/20250101T000000Z-bx_late-1"' >"$STUB/at-save" && rm "$STUB/saves" && : >"$STUB/boat.calls"
    ask boat
    check "raw-kept: two late saves of early runs both stay" test "$(kept_raw | wc -l | tr -d ' ') $(kept_raw | head -n 2 | cut -d - -f 2 | tr '\n' ' ')" = "20 bx_late bx_9 "
    rm -rf "$lost" && rm "$STUB/saves" && : >"$STUB/boat.calls"
    echo 'if [ -e "$part/stderr" ]; then sleep 1.1; mkdir "$lost/20250101T000000Z-bx_mid-1"; sleep 1.1; else rm "$home/stub/saves"; fi' >"$STUB/at-save"
    ask boat
    check "raw-kept: the age of a folder counts from the end of its save" test -d "$lost/20250101T000000Z-bx_mid-1" -a "$lost/$(kept_raw | tail -n 1)" -nt "$lost/20250101T000000Z-bx_mid-1"
    for n in 'echo mine >"$lost/$name"' 'mkdir "$lost/$name" && echo mine >"$lost/$name/stdout"' 'ln -s "$home/elsewhere" "$lost/$name"' 'mkdir "$part" && echo mine >"$part/stdout"'; do
        rm -rf "$lost" && mkdir -p "$lost" "$CASE/home/elsewhere" && echo "$n" >"$STUB/at-name" && : >"$STUB/boat.calls"
        ask boat
        taken=$lost/$(kept_raw)
        check "raw-kept: the name is taken by $n: it is said" nothing 75 "no result from a test machine (boat: the run ended with exit 1, its output could not be kept, $none)"
        case "$n" in echo*) at="$taken mine" ;; ln*) at=" " ;; *) at="stdout mine" ;; esac
        check "raw-kept: the name is taken by $n: it stays" test "$(ls -A "$taken") $(cat "$taken" "$taken/stdout" 2>/dev/null)" = "$at"
    done
}
boat_prints() {
    local rc
    env -i HOME="$CASE/home" PATH="$CASE/bin:$PATH" LANG=C /bin/bash "$REPO/scripts/vm/boat/boat-pool.sh" "$@" --billed --pool prepublish-google --type default ${boat_rest[@]+"${boat_rest[@]}"} >"$CASE/boat.out" 2>"$CASE/boat.err" </dev/null
    rc=$?
    echo "$rc $(sed -n 's/^boat-pool: //p' "$CASE/boat.err" | tail -n 1)"
}
case_all_busy() {
    local full="every sandbox is busy and the pool is full" reason state="$CASE/home/.himmel/vm/boat-pool/prepublish-google"
    local -a boat_rest=(--timeout 100 --wait-secs 0 --payload "$CASE/boat-payload" -- true)
    mkdir -p "$state" "$CASE/boat-payload" && cp "$CASE/home/.himmel/vm/boat-pool/prepublish/watcher.pid" "$state/" && echo x >"$CASE/boat-payload/x" && cp "$F/limits.json" "$CASE/limits"
    for reason in 'active-cap .activeSandboxes=100' 'remote-window-minute .starts.minute.used=100' 'remote-window-hour .starts.hour.used=100'; do
        jq "${reason#* }" "$CASE/limits" >"$F/limits.json"
        check "all-busy: Boat's pool itself says ${reason%% *}" test "$(boat_prints run)" = "125 admission refused: ${reason%% *}"
    done
    cp "$CASE/limits" "$F/limits.json"
    boat_rest=()
    boat_prints acquire >"$CASE/acquired"
    jq --argjson pid "$$" --argjson t "$(date +%s)" '.sandboxes[0].busy = {pid: $pid, since: $t, until: ($t + 5000)}' "$state/pool.json" >"$CASE/pool.new" && mv "$CASE/pool.new" "$state/pool.json"
    boat_rest=(--max-sandboxes 1 --timeout 100 --wait-secs 0 --payload "$CASE/boat-payload" -- true)
    check "all-busy: Boat's pool itself says that it is full" test "$(boat_prints run)" = "125 $full"
    stand_in_pools
    short_waits
    jobs_are ok
    echo "0 75 every machine of Google is busy" >"$STUB/google.does"
    ask google
    check "all-busy: Google busy, Boat free" ran_at boat
    echo "0 125 $full" >"$STUB/boat.does" && : >"$STUB/google.calls" && : >"$STUB/boat.calls"
    ask google
    check "all-busy: both only busy" nothing 76 "no result from a test machine (google: only busy; boat: only busy)"
    echo "0 125 no machine of Google is left" >"$STUB/google.does" && : >"$STUB/google.calls" && : >"$STUB/boat.calls"
    ask google
    check "all-busy: Google broken, Boat full" nothing 76 "no result from a test machine (google: no machine of Google is left; boat: only busy)"
    echo "0 125 two sandboxes could not be prepared" >"$STUB/boat.does" && : >"$STUB/google.calls" && : >"$STUB/boat.calls"
    ask google
    check "all-busy: another failure with the same code is broken" nothing 75 "no result from a test machine (google: no machine of Google is left; boat: two sandboxes could not be prepared)"
    for reason in active-cap remote-window-minute remote-window-hour local-day-budget remote-window-day included-starts-used; do
        echo "0 125 admission refused: $reason" >"$STUB/boat.does" && echo answer >>"$STUB/boat.does" && : >"$STUB/google.calls" && : >"$STUB/boat.calls"
        ask google
        check "all-busy: $reason: Boat is asked again" ran_at boat
        check "all-busy: $reason: twice" asked 1 2
    done
    for reason in 1 2 3 4 5 6 7 8 9; do echo "0 125 admission refused: active-cap"; done >"$STUB/boat.does"
    : >"$STUB/google.calls" && : >"$STUB/boat.calls"
    ask google
    check "all-busy: active-cap until the end is only busy" nothing 76 "no result from a test machine (google: no machine of Google is left; boat: only busy)"
    printf '%s\n' '0 125 instabox refused: barred ticket\nboat-pool: admission refused: active-cap' '0 125 two sandboxes could not be prepared' >"$STUB/boat.does"
    : >"$STUB/google.calls" && : >"$STUB/boat.calls"
    ask google
    check "all-busy: a second try keeps InstaBox's reason" nothing 75 "no result from a test machine (google: no machine of Google is left; boat: two sandboxes could not be prepared; instabox: barred ticket; use the Mac)"
    local limit
    while IFS='|' read -r reason limit; do
        printf '%s\n' "0 125 admission refused: active-cap\\nboat-pool: $reason" answer >"$STUB/boat.does"
        : >"$STUB/google.calls" && : >"$STUB/boat.calls"
        ask google
        check "all-busy: InstaBox's $limit ends it" nothing 75 "no result from a test machine (google: no machine of Google is left; boat: admission refused: active-cap; instabox: $limit)"
        check "all-busy: InstaBox's $limit: no second try" asked 1 1
    done <<'ROWS'
instabox start unclear for pool-1; no retry|start unclear for pool-1; no retry
instabox copy failed\nboat-pool: provider=instabox machine=pool-1 commit=abc exit=125|copy failed
provider=instabox machine=pool-1 commit=abc exit=125|the run ended with exit 125
ROWS
    while IFS='|' read -r reason limit; do
        for _ in 1 2 3 4 5 6 7 8 9; do echo "0 125 admission refused: $reason"; done >"$STUB/boat.does"
        : >"$STUB/google.calls" && : >"$STUB/boat.calls"
        ask google
        check "all-busy: $reason until the end names the limit" nothing 75 "no result from a test machine (google: no machine of Google is left; boat: admission refused: $reason, the limit is $limit)"
    done <<'ROWS'
local-day-budget|startsPerDay of the Boat entry in vm.places
remote-window-day|the share of the Boat account's day window (on paid100 set in ~/.himmel/vm/boat-limits.json)
included-starts-used|the included starts of the Boat plan
ROWS
}
case_boat_not_measured() {
    stand_in_pools
    jobs_are ok
    ask boat-google
    check "boat-not-measured: refused" nothing 75 "boat-google can't be used yet: Boat's time isn't measured"
    check "boat-not-measured: nothing is sent" asked 0 0
    ask boat-google --boat-secs 200
    check "boat-not-measured: a value that leaves no time for the tests" test "$rc" = 2 -a ! -e "$OUT"
    check "boat-not-measured: it is said" grep -qxF "pr-check-offbox: --boat-secs takes a number from 201 to 4200" "$CASE/err"
    check "boat-not-measured: then nothing is sent either" asked 0 0
    ask boat-google --boat-secs 3000
    check "boat-not-measured: with a value Boat is asked first" ran_at boat
    check "boat-not-measured: with that value" grep -q -- '--timeout 3000 ' "$STUB/boat.calls"
}
case_boat_hours() {
    local hours
    stand_in_pools 'BOAT_RUN_SECS=""' 'BOAT_RUN_SECS="3000"'
    jobs_are ok
    echo "0 125 no machine is left" | tee "$STUB/google.does" "$STUB/again" >/dev/null
    for hours in 61 60 null; do
        echo "$hours" >"$STUB/hours" && : >"$STUB/google.calls" && : >"$STUB/boat.calls"
        cp "$STUB/again" "$STUB/google.does"
        ask google
        case "$hours" in
            61) check "boat-hours: google: 61 left" ran_at boat ;;
            60) check "boat-hours: google: 60 left" nothing 75 "no result from a test machine (google: no machine is left; boat: Boat's plan has 60 hours left, and the last check stops at 60)" ;;
            *) check "boat-hours: google: no number" nothing 75 "no result from a test machine (google: no machine is left; boat: the hours left in Boat's plan cannot be read)" ;;
        esac
        rm "$STUB/google.does" && : >"$STUB/google.calls" && : >"$STUB/boat.calls"
        ask boat-google
        if [ "$hours" = 61 ]; then check "boat-hours: boat-google: 61 left" ran_at boat; else
            check "boat-hours: boat-google: $hours: Google gets the check" ran_at google
            check "boat-hours: boat-google: $hours: it is said" grep -q '^OFFBOX not run at boat: .*hours left' "$CASE/err"
        fi
    done
}
left_out_says() { (cd "$WT" && in_env env HOME="$CASE/moved" "$CLIENT_BASH" "$CLIENT" left-out) >"$CASE/stdout" 2>"$CASE/err" && [ "$(cat "$CASE/stdout")" = "$1" ] && [ ! -s "$CASE/err" ]; }
case_left_out_setting() {
    local on='{"policy":{"PREPUBLISH_LEFT_OUT":"boat"}}' value
    local account="$CASE/home/.himmel/config.json" used="$CASE/moved/.himmel/config.json"
    mkdir -p "$CASE/moved/.himmel"
    echo "$on" >"$account" && echo "$on" >"$used"
    check "left-out-setting: boat in both files is on" left_out_says boat
    (cd "$WT" && in_env env HOME="$CASE/moved" "$CLIENT_BASH" "$CLIENT" place) >"$CASE/stdout" 2>"$CASE/err"
    check "left-out-setting: it says nothing about where the whole last check runs" test ! -s "$CASE/stdout"
    echo '{"policy":{}}' >"$account"
    check "left-out-setting: only in the file in use: off" left_out_says ""
    echo "$on" >"$account" && echo '{"policy":{}}' >"$used"
    check "left-out-setting: only in the account's own file: off" left_out_says ""
    for value in '{"policy":{"PREPUBLISH_LEFT_OUT":"google"}}' '{"policy":{"PREPUBLISH_OFFBOX":"boat"}}' '{"PREPUBLISH_LEFT_OUT":"boat"}' '{"policy"'; do
        echo "$value" | tee "$account" >"$used"
        check "left-out-setting: $value in both: off" left_out_says ""
    done
    echo "$on" >"$CASE/real.json" && echo "$on" >"$account" && rm "$used" && ln -s "$CASE/real.json" "$used"
    check "left-out-setting: a linked file in use: off" left_out_says ""
    rm "$used" && echo "$on" >"$used" && rm "$account" && ln -s "$CASE/real.json" "$account"
    check "left-out-setting: a linked file of the account: off" left_out_says ""
    rm "$account" "$used"
    check "left-out-setting: no file: off" left_out_says ""
}
lint_at_says() { (cd "$WT" && in_env env HOME="$CASE/moved" "$CLIENT_BASH" "$CLIENT" lint-at) >"$CASE/stdout" 2>"$CASE/err" && [ "$(cat "$CASE/stdout")" = "$1" ] && [ ! -s "$CASE/err" ]; }
case_lint_at_setting() {
    local on='{"policy":{"PREPUBLISH_LINT_AT":"my-mac.local"}}' value
    local account="$CASE/home/.himmel/config.json" used="$CASE/moved/.himmel/config.json"
    mkdir -p "$CASE/moved/.himmel"
    echo "$on" | tee "$account" >"$used"
    check "lint-at-setting: a machine in both files is named" lint_at_says my-mac.local
    echo '{"policy":{}}' >"$account"
    check "lint-at-setting: only in the file in use: off" lint_at_says ""
    echo "$on" >"$account" && echo '{"policy":{"PREPUBLISH_LINT_AT":"other"}}' >"$used"
    check "lint-at-setting: two different machines: off" lint_at_says ""
    for value in -oProxyCommand=x 'mac other' 'mac;x' ''; do
        printf '{"policy":{"PREPUBLISH_LINT_AT":"%s"}}\n' "$value" | tee "$account" >"$used"
        check "lint-at-setting: '$value' is no machine: off" lint_at_says ""
    done
}
tests_here_says() {
    (cd "$WT" && in_env env HOME="$CASE/moved" "$CLIENT_BASH" "$CLIENT" tests-here) >"$CASE/stdout" 2>"$CASE/err"
    rc=$?
    [ "$rc" = "$1" ] && [ "$(cat "$CASE/stdout")" = "$2" ] && if [ -n "$3" ]; then grep -qF -- "$3" "$CASE/err"; else [ ! -s "$CASE/err" ]; fi
}
case_tests_here() {
    local off='{"policy":{"PREPUBLISH_TESTS_HERE":"off"}}' none='{"policy":{}}' account="$CASE/home/.himmel" used="$CASE/moved/.himmel" file value
    mkdir -p "$used"
    for value in "$none" '{"version":1}' '{"policy":null}' '{"policy":{"PREPUBLISH_TESTS_HERE":"on"}}'; do
        echo "$value" | tee "$account/config.json" >"$used/config.json"
        check "tests-here: $value in both files: nothing" tests_here_says 0 "" ""
    done
    echo "$off" | tee "$account/config.json" >"$used/config.json"
    (cd "$WT" && in_env env HOME="$CASE/moved" LC_ALL=xx_NONE "$CLIENT_BASH" "$CLIENT" tests-here) >"$CASE/stdout" 2>"$CASE/err"
    check "tests-here: with a missing language off is still off" [ "$? $(cat "$CASE/stdout")" = "0 off" ]
    check "tests-here: bash never switches its own language" [ "$(grep -c 'pr-check-offbox.sh: .*setlocale' "$CASE/err")" = 0 ]
    mkdir -p "$CASE/noenv" && printf '#!/bin/sh\necho "env: ls: No such file or directory" >&2\nexit 1\n' >"$CASE/noenv/env" && chmod +x "$CASE/noenv/env"
    (cd "$WT" && in_env "$(command -v env)" HOME="$CASE/moved" PATH="$CASE/noenv:$PATH" "$CLIENT_BASH" "$CLIENT" tests-here) >"$CASE/stdout" 2>"$CASE/noenv.err"
    check "tests-here: ls cannot start: cannot tell" [ "$? $(cat "$CASE/stdout") $(grep -c ' cannot be read$' "$CASE/noenv.err")" = "2  1" ]
    echo "$none" | tee "$account/config.json" >"$used/config.json"
    for file in "$account/config.json" "$used/config.json"; do
        echo "$off" >"$file"
        check "tests-here: off only in ${file#"$CASE/"}" tests_here_says 0 off ""
        mv "$file" "$CASE/real.json" && ln -s "$CASE/real.json" "$file"
        check "tests-here: off behind a link at ${file#"$CASE/"}" tests_here_says 0 off ""
        rm "$file" && ln -s "$CASE/nowhere" "$file"
        check "tests-here: a link without a target at ${file#"$CASE/"}: cannot tell" tests_here_says 2 "" "$file is a link that leads nowhere"
        rm "$file"
        for value in '{"policy"' '' '[]' '{"policy":[]}' '{} {}'; do
            printf '%s' "$value" >"$file"
            check "tests-here: ${value:-an empty file} at ${file#"$CASE/"}: cannot tell" tests_here_says 2 "" "$file cannot be read as settings"
        done
        for value in '"OFF"' '"no"' '""' false null; do
            echo '{"policy":{"PREPUBLISH_TESTS_HERE":'"$value"'}}' >"$file"
            check "tests-here: the value $value at ${file#"$CASE/"}: cannot tell" tests_here_says 2 "" "PREPUBLISH_TESTS_HERE in $file is neither on nor off"
        done
        echo "$off" >"$file"
        if [ "$(id -u)" = 0 ]; then
            SKIPPED=$((SKIPPED + 1))
            echo "SKIP tests-here: root reads every file"
        else
            chmod 000 "$file"
            check "tests-here: ${file#"$CASE/"} may not be read: cannot tell" tests_here_says 2 "" "$file cannot be read as settings"
            chmod 600 "$file" && chmod 000 "${file%/*}"
            check "tests-here: the folder of ${file#"$CASE/"} cannot be searched: cannot tell" tests_here_says 2 "" "$file cannot be read"
            chmod 700 "${file%/*}"
        fi
        rm "$file"
        check "tests-here: no file at ${file#"$CASE/"}: the other one alone decides" tests_here_says 0 "" ""
        echo "$none" >"$file"
    done
    echo "$off" >"$account/config.json" && rm -r "$used"
    SEAMS=(HIMMEL_POLICY_FOLLOWS_HOME=1)
    check "tests-here: the current home is empty and asks to be followed: the account's file counts" tests_here_says 0 off ""
    SEAMS=(OFFBOX_TEST_HOME="$CASE/nowhere")
    check "tests-here: the account's home folder does not exist: it counts as no second home" tests_here_says 0 "" ""
    SEAMS=()
    own_anchor && swap "$CLIENT" /usr/bin/id "$CASE/bin/made-up-id"
    shim made-up-id 'echo 4242; [ "$1" = -u ]'
    check "tests-here: the system has no entry for the account: the current home alone decides" tests_here_says 0 "" ""
    shim made-up-id '[ "$1" = -u ] && echo 4242'
    check "tests-here: the system gives no answer about the account: cannot tell" tests_here_says 2 "" "the system does not name this account"
    shim made-up-id 'if [ "$1" = -u ]; then echo 4242; else echo "a name; with more"; fi'
    check "tests-here: the system names no home: cannot tell" tests_here_says 2 "" "the system names no home for this account"
    rm "$account/config.json"
    shim made-up-id 'if [ "$1" = -u ]; then echo 4242; else echo someone; fi'
    check "tests-here: no file in either home: nothing" tests_here_says 0 "" ""
}
left_out_on() { jq '.policy.PREPUBLISH_LEFT_OUT = "boat"' "$CASE/home/.himmel/config.json" >"$CASE/on.json" && mv "$CASE/on.json" "$CASE/home/.himmel/config.json" || exit 1; }
case_left_out_boat_only() {
    stand_in_pools
    jobs_are ok
    ask boat
    check "left-out-boat-only: a typed run without the setting is refused" test "$rc" = 3 -a ! -e "$OUT"
    check "left-out-boat-only: it is said" grep -qxF "pr-check-offbox: the order boat needs the setting PREPUBLISH_LEFT_OUT, and it is off" "$CASE/err"
    check "left-out-boat-only: without the setting nothing is sent" asked 0 0
    left_out_on
    ask boat-google
    check "left-out-boat-only: boat-google stays closed" nothing 75 "boat-google can't be used yet: Boat's time isn't measured"
    check "left-out-boat-only: then nothing is sent" asked 0 0
    ask boat --boat-secs 3100
    check "left-out-boat-only: with a time given by hand it runs" ran_at boat
    check "left-out-boat-only: with that time" grep -q -- '--timeout 3100 ' "$STUB/boat.calls"
    : >"$STUB/boat.calls"
    ask boat
    check "left-out-boat-only: Boat's result counts" ran_at boat
    check "left-out-boat-only: Boat has its own time, and no waiting" grep -qE '^run --billed --pool prepublish-google --max-sandboxes 100 --max-starts-per-day place.* --timeout 4200 --wait-secs 0 ' "$STUB/boat.calls"
    check "left-out-boat-only: the pool may take a second service" test "$(grep -c -- --boat-only "$STUB/boat.calls")" = 0
    echo "0 125 no machine is left" >"$STUB/boat.does" && : >"$STUB/boat.calls"
    ask boat
    check "left-out-boat-only: Boat down: no result" nothing 75 "no result from a test machine (boat: no machine is left)"
    echo "0 125 every sandbox is busy and the pool is full" >"$STUB/boat.does" && : >"$STUB/boat.calls"
    ask boat
    check "left-out-boat-only: Boat only busy" nothing 76 "no result from a test machine (boat: only busy)"
    check "left-out-boat-only: no machine and no price is asked of Google" test ! -s "$STUB/google.calls" -a ! -e "$STUB/google.status"
}
case_left_out_no_start() {
    local reason state="$CASE/home/.himmel/vm/boat-pool/prepublish-google"
    local -a boat_rest=(--timeout 100 --wait-secs 0 --payload "$CASE/boat-payload" -- true)
    mkdir -p "$state" "$CASE/boat-payload" && cp "$CASE/home/.himmel/vm/boat-pool/prepublish/watcher.pid" "$state/" && echo x >"$CASE/boat-payload/x" && cp "$F/limits.json" "$CASE/limits"
    for reason in 'extra-starts-not-fail .keepGoing.mode="continue"' 'next-start-paid .nextStartDollars=1' 'remote-window-day .starts.day.used=200'; do
        jq "${reason#* }" "$CASE/limits" >"$F/limits.json"
        check "left-out-no-start: Boat's pool itself says ${reason%% *}" test "$(boat_prints run)" = "125 admission refused: ${reason%% *}"
    done
    cp "$CASE/limits" "$F/limits.json"
    boat_rest=(--max-starts-per-day 0 "${boat_rest[@]}")
    check "left-out-no-start: Boat's pool itself says local-day-budget" test "$(boat_prints run)" = "125 admission refused: local-day-budget"
    stand_in_pools
    left_out_on
    jobs_are ok
    for reason in extra-starts-not-fail next-start-paid; do
        echo "0 125 admission refused: $reason" >"$STUB/boat.does" && : >"$STUB/boat.calls"
        ask boat
        check "left-out-no-start: $reason: refused with its reason" nothing 75 "no result from a test machine (boat: admission refused: $reason)"
        check "left-out-no-start: $reason: Boat is asked once" asked 0 1
    done
    local no rest empty="admission refused: starts-used-up: all 924 included starts of the last 24 hours are used, the next one frees at 2027-01-02 04:04:32 UTC, and the wallet does not cover a paid start" watcher="boat-pool: the watcher stays in this session's scope; if the session ends, end idle sandboxes with: boat-pool.sh reap --pool prepublish-google"
    printf '0 125 %s\\n%s\n' "$empty" "$watcher" >"$STUB/boat.does" && : >"$STUB/boat.calls"
    ask boat
    check "left-out-no-start: the line on the watcher does not hide Boat's reason" nothing 75 "no result from a test machine (boat: $empty)"
    while IFS='|' read -r no rest; do
        printf '0 125 starting instabox\\nboat-pool: instabox refused: %s\\nboat-pool: %s\\n%s\n' "$no" "$empty" "$watcher" >"$STUB/boat.does" && : >"$STUB/boat.calls"
        ask boat
        check "left-out-no-start: each service with its own reason: $no" nothing 75 "no result from a test machine (boat: $empty; instabox: $no$rest)"
    done <<'ROWS'
unpublished change to guard or trust files|; use the Mac, or ask again after the push
vm.places keeps unpublished commits off InstaBox|; use the Mac, or ask again after the push
barred ticket|; use the Mac
unknown ticket or internal change|; use the Mac
shared guard policy or barred list denied the change or is unavailable (rule: listed)|; use the Mac
no free machine or included start, or limits unsafe or unreadable|
ROWS
    printf '%s\n' '0 125 starting instabox\nboat-pool: instabox refused: unpublished change to guard or trust files\nboat-pool: start refused: the scan found a secret' >"$STUB/boat.does" && : >"$STUB/boat.calls"
    ask boat
    check "left-out-no-start: the scan refuses after InstaBox: both reasons" nothing 75 "start refused: the scan found a secret; instabox: unpublished change to guard or trust files; use the Mac, or ask again after the push"
    printf '%s\n' '0 125 starting instabox\nboat-pool: instabox start unclear for pool-1; no retry' >"$STUB/boat.does" && : >"$STUB/boat.calls"
    ask boat
    check "left-out-no-start: an unclear start is InstaBox's" nothing 75 "no result from a test machine (instabox: start unclear for pool-1; no retry)"
    printf '%s\n' '0 125 started instabox-pool-1 (slot s)\nboat-pool: instabox copy failed\nboat-pool: provider=instabox machine=pool-1 commit=abc exit=125' >"$STUB/boat.does" && : >"$STUB/boat.calls"
    ask boat
    check "left-out-no-start: a failed copy is InstaBox's" nothing 75 "no result from a test machine (instabox: copy failed, $(kept_at))"
    printf '%s\n' '0 125 boat refused: vm.places keeps it off Boat\nboat-pool: started instabox-pool-1 (slot s)\nboat-pool: instabox copy failed\nboat-pool: provider=instabox machine=pool-1 commit=abc exit=125\nboat-pool: cannot delete pool-1; reap retries it' >"$STUB/boat.does" && : >"$STUB/boat.calls"
    ask boat
    check "left-out-no-start: Boat's own refusal stays, and a line after the failed copy is no reason" nothing 75 "no result from a test machine (boat: boat refused: vm.places keeps it off Boat; instabox: copy failed, $(kept_at))"
    rm "$STUB/boat.does" && : >"$STUB/boat.calls" && echo 60 >"$STUB/hours"
    ask boat
    check "left-out-no-start: 60 hours left" nothing 75 "no result from a test machine (boat: Boat's plan has 60 hours left, and the last check stops at 60)"
    jq '.vm.places = [{"kind":"boat"},{"kind":"instabox","org":"o","repository":"https://github.com/o/r","policyDir":"/p","atOnce":1,"startsPerDay":1}]' "$CASE/home/.himmel/config.json" >"$CASE/places.json" &&
        cp "$CASE/home/.himmel/config.json" "$CASE/no-places.json" && cp "$CASE/places.json" "$CASE/home/.himmel/config.json" || exit 1
    : >"$STUB/boat.calls"
    ask boat
    check "left-out-no-start: 60 hours left, with InstaBox in the list: it runs there" ran_at boat
    check "left-out-no-start: 60 hours left, with InstaBox in the list: Boat is left out" grep -q -- ' --no-boat ' "$STUB/boat.calls"
    printf '%s\n' '0 125 starting instabox\nboat-pool: instabox refused: barred ticket' >"$STUB/boat.does" && : >"$STUB/boat.calls"
    ask boat
    check "left-out-no-start: 60 hours left and InstaBox refuses: both reasons" nothing 75 "no result from a test machine (boat: Boat's plan has 60 hours left, and the last check stops at 60; instabox: barred ticket; use the Mac)"
    printf '%s\n' '0 125 started instabox-pool-1 (slot s)\nboat-pool: instabox copy failed\nboat-pool: provider=instabox machine=pool-1 commit=abc exit=125' >"$STUB/boat.does" && : >"$STUB/boat.calls"
    ask boat
    check "left-out-no-start: 60 hours left and InstaBox's copy fails: both reasons" nothing 75 "no result from a test machine (boat: Boat's plan has 60 hours left, and the last check stops at 60; instabox: copy failed, $(kept_at))"
    rm "$STUB/boat.does"
    cp "$CASE/no-places.json" "$CASE/home/.himmel/config.json" || exit 1
    rm "$STUB/hours"
    git -C "$WT" checkout -q -B "fix/himmel-$LISTED-made-up"
    ask boat
    check "left-out-no-start: a ticket on the never-to-Boat list" nothing 75 "no result from a test machine (boat: this change may not go to Boat)"
    git -C "$WT" checkout -q -B "fix/himmel-$OPEN-again"
    ask boat
    check "left-out-no-start: control: without all this Boat is asked" ran_at boat
    : >"$STUB/boat.calls"
    write "$PEM" x
    ask boat
    check "left-out-no-start: a fenced path has a code of its own" test "$rc" = 4
    check "left-out-no-start: nothing started" asked 0 0
}
case_left_out_answers() {
    stand_in_pools
    left_out_on
    jobs_are ok ok2
    ask boat
    check "left-out-answers: control: a whole answer passes" test "$rc $(cut -f 2 "$OUT/verdicts" | sort | uniq -c | tr -s ' ')" = "0  2 pass"
    echo 'nonce=9999' >"$STUB/boat.edit"
    ask boat
    check "left-out-answers: another run's number" nothing 75 "no result from a test machine (boat: the result belongs to another run, $(kept_at), no line of it says why)"
    echo 'filter=".after = \"0\" | .changed = [\"helper.txt\"]"' >"$STUB/boat.edit"
    ask boat
    check "left-out-answers: another tree makes every test red" test "$rc $(cut -f 2,5 "$OUT/verdicts" | sort -u)" = "0 red	the checkout there was not the head's tree: helper.txt"
    printf '%s\n' 'line_of() { case "$1" in *ok2.sh) ;; *) echo "[PASS] $1 (1s)" ;; esac; }' 'manifest() { echo "ran 0 scripts/t/test-ok.sh"; }' >"$STUB/boat.edit"
    ask boat
    check "left-out-answers: a test the answer leaves out is red" says ok2 red 125 "no line of the log names it"
    check "left-out-answers: its neighbour passes" says ok pass 0
    rm "$STUB/boat.edit"
    swap "$ANCHOR/scripts/vm/boat/boat-pool.sh" '"OFFBOX1 %s "' '"OFFBOX1 0%s "' && publish "$CASE_NAME"
    again
    check "left-out-answers: a wrong SHA-256" nothing 75 "no result from a test machine (boat: the result does not match its SHA-256, $(kept_at), no line of it says why)"
}
case_nothing_leaves() {
    stand_in_pools
    jobs_are ok
    git -C "$ANCHOR" -c user.name=t -c user.email=t@localhost commit -q --allow-empty -m private
    ask google
    check "nothing-leaves: a commit in use that is not public" nothing 75 "the commit $(git -C "$ANCHOR" rev-parse HEAD | cut -c1-12) of the himmel copy in use is not public -> in $ANCHOR switch to a commit that is on GitHub"
    git -C "$ANCHOR" reset -q --hard HEAD~1
    echo '# changed' >>"$ANCHOR/scripts/ci/suite-reasons.tsv"
    ask google
    check "nothing-leaves: changed files in use" nothing 75 "the himmel copy in use has changed or staged files:  M scripts/ci/suite-reasons.tsv -> in $ANCHOR run git restore --staged . (it deletes no file), then git stash if a file is still changed"
    git -C "$ANCHOR" checkout -q -- .
    for n in 1 2 3 4 5 6 7; do echo loose >"$ANCHOR/loose-$n"; done
    git -C "$ANCHOR" add loose-1 loose-2 loose-3 loose-4 loose-5 loose-6 loose-7
    ask google
    check "nothing-leaves: staged files in use are named" nothing 75 "the himmel copy in use has changed or staged files: A  loose-1, A  loose-2, A  loose-3, A  loose-4, A  loose-5 and 2 more -> in $ANCHOR run git restore --staged . (it deletes no file), then git stash if a file is still changed"
    git -C "$ANCHOR" restore --staged .
    long=$(printf 'x%.0s' $(seq 240))
    for n in 1 2; do echo long >"$ANCHOR/long-$n$long"; done
    mkdir "$ANCHOR/a$long" && echo long >"$ANCHOR/a$long/b$long"
    git -C "$ANCHOR" add "a$long"
    ask google
    check "nothing-leaves: a name that does not fit is counted" nothing 75 "the himmel copy in use has changed or staged files: 1 with long names -> in $ANCHOR run git restore --staged . (it deletes no file), then git stash if a file is still changed"
    git -C "$ANCHOR" restore --staged .
    git -C "$ANCHOR" add "long-1$long" "long-2$long"
    ask google
    check "nothing-leaves: long names are whole or counted" nothing 75 "the himmel copy in use has changed or staged files: A  long-1$long and 1 more -> in $ANCHOR run git restore --staged . (it deletes no file), then git stash if a file is still changed"
    git -C "$ANCHOR" restore --staged .
    printf 'shell\n' >"$CASE/jobs"
    ask google
    check "nothing-leaves: a malformed list of jobs" nothing 75 "the jobs are malformed"
    jobs_are ok
    write "$PEM" x
    ask google
    check "nothing-leaves: a fenced path has a code of its own" test "$rc" = 4
    check "nothing-leaves: no call" asked 0 0
}
case_loose_files() {
    stand_in_pools
    jobs_are ok
    echo loose >"$ANCHOR/loose"
    ask google
    check "loose-files: a loose file in the copy in use stops nothing" test "$rc" = 0
}
case_foreign_code() {
    local n
    stand_in_pools
    jobs_are ok
    for n in 4 76 3 2; do
        echo "0 $n something" | tee "$STUB/google.does" >"$STUB/boat.does"
        : >"$STUB/google.calls" && : >"$STUB/boat.calls"
        ask google
        check "foreign-code: a pool's $n is no result" rc_is 75
    done
}
case_deny_list() {
    local line
    stand_in_pools
    jobs_are ok
    echo "$T/test-ok.sh" >"$CASE/deny"
    SEAMS=(SUITE_PARALLEL_DENY="$CASE/deny")
    ask google --cap SUITE_TIMEOUT=77
    check "deny-list: it goes along" cmp -s "$CASE/deny" "$STUB/sent/deny"
    check "deny-list: the caller's limit goes along" grep -qx SUITE_TIMEOUT=77 "$STUB/sent/meta"
    printf '# a private note\n\n%s it is slow\n  */test-ok2.sh\n' "$T/test-ok.sh" >"$CASE/deny"
    ask google
    check "deny-list: only the patterns go" test "$(cat "$STUB/sent/deny")" = "$T/test-ok.sh"$'\n''*/test-ok2.sh'
    : >"$STUB/google.calls"
    for line in 'made-up-word' 'name=made-up/value.sh' "$T/test-ok.txt" 'test-ok.sh'; do
        printf '%s\n%s\n' "$T/test-ok.sh" "$line" >"$CASE/deny"
        ask google
        check "deny-list: $line is no path of a suite" nothing 75 "the list of SUITE_PARALLEL_DENY holds something other than paths of suites"
        check "deny-list: $line: it isn't named" test -z "$(grep -F "$line" "$CASE/err")"
    done
    for line in missing folder; do
        rm -rf "$CASE/deny"
        [ "$line" = missing ] || mkdir "$CASE/deny"
        ask google
        check "deny-list: $line" nothing 75 "cannot read the list of SUITE_PARALLEL_DENY"
    done
    check "deny-list: a broken list sends nothing" asked 0 0
}

mounts_of() {
    local row
    for row in "/ ext4 rw" "$@"; do echo "none $row 0 0"; done
}
machine() {
    local home="$CASE/machines/$2"
    mkdir -p "$home/.machine/tools" "$home/.machine/spool/crontabs" && : >"$home/.machine/sessions" && printf 'ID=ubuntu\nVERSION_ID="24.04"\n' >"$home/.machine/os-release" && packages | awk '{ print $1, $2 }' >"$home/.machine/packages" && program "$home/.machine/tools/made-up-tool" : && mounts_of >"$home/.machine/table" || exit 1
    jq --arg name "$1" --arg address "$2" '.machines += [{name: $name, address: $address}]' "$POOL" >"$POOL.new" && mv "$POOL.new" "$POOL" || exit 1
}
real_places() {
    local state="$CASE/home/.himmel/state"
    POOL="$state/google-pool.json" M1="$CASE/machines/203.0.113.1/.machine" MB="$CASE/home/.machine"
    mkdir -p "$state" "$CASE/leases" "$CASE/home/.local/bin" "$CASE/home/.himmel/vm/boat-pool/prepublish-google" "$MB/tools" "$MB/spool" || exit 1
    cp "$CASE/home/.himmel/vm/boat-pool/prepublish/watcher.pid" "$CASE/home/.himmel/vm/boat-pool/prepublish-google/"
    ticket "$CASE/home"
    jq -n --arg key "$HOSTKEY" '{policy: {PREPUBLISH_GOOGLE_HOSTKEY: $key}}' >"$CASE/home/.himmel/config.json"
    : >"$CASE/key" && echo 17.5 >"$CASE/money"
    jq -n --arg d "$CASE" '{login: "tester", key: ($d + "/key"), lease_dir: ($d + "/leases"), stop_file: ($d + "/closed"), money_file: ($d + "/money"), machines: []}' >"$POOL"
    machine g1 203.0.113.1
    : >"$MB/sessions" && printf 'ID=ubuntu\nVERSION_ID="24.04"\n' >"$MB/os-release" && echo "python3 3.12.3-0ubuntu2" >"$MB/packages" && program "$MB/tools/made-up-tool" : && mounts_of >"$MB/table"
    : >"$F/always-json" && cp "$CASE/bin/boat" "$CASE/home/.local/bin/boat" && ln -s "$F" "$CASE/home/.local/fake"
    jq '.planIncluded = {vmHoursRemaining: 171}' "$F/limits.json" >"$F/limits.new" && mv "$F/limits.new" "$F/limits.json"
    program "$CASE/home/.local/bin/gitleaks" '[ "$1" != stdin ] || cat >/dev/null'
    program "$CASE/home/.local/bin/ssh" 'command=${!#} where=${*: -2:1}
home='"'$CASE'"'/machines/${where#*@}
echo "$*" >>'"'$CASE'"'/ssh.log
[ -d "$home" ] && [ ! -e "$home/off" ] || exit 255
[ ! -e "$home/half" ] || { cat >/dev/null & }
if [ -e "$home/lose" ] && [ "$command" != "sudo -n true" ]; then
    mkfifo "$home/in" && { cat <&0 >"$home/in" & } && fed=$!
    (cd "$home" && exec env -i HOME="$home" PATH="'"$WORK"'/stand-ins/login:/usr/local/bin:/usr/bin:/bin" bash -c "$command" <"$home/in" >/dev/null 2>"$home/far.err") &
    for _ in $(seq 300); do [ ! -s "$home/.machine/passwd" ] || break; sleep 0.1; done
    kill "$fed"
    exit 255
fi
cd "$home" && exec env -i HOME="$home" PATH="'"$WORK"'/stand-ins/login:/usr/local/bin:/usr/bin:/bin" bash -c "$command"'
}
sum_of() { { sha256sum "$1" 2>/dev/null || shasum -a 256 "$1"; } | cut -d ' ' -f 1; }
JAVA_PIN=18f44fab9065217f3ba61d0eef8a7b5f3c3713aa7293001b0d4ac10ede3850f0
write_registry() {
    local b="$CASE/hand/u/himmel/model" zero=0000000000000000000000000000000000000000
    jq -n --arg tlc "$(sum_of "$WORK/tools/tlc")" --arg spec "$(sum_of "$b/M.tla")" --arg cfg "$(sum_of "$b/M.cfg")" --arg control "$(sum_of "$b/C.cfg")" --arg other "$(sum_of "$b/N.tla")" --arg zero "$zero" --arg suite "$T/test-stray.sh" '
        {v: 1, tlc: {version: "1.7.4", sha256: $tlc, jvm_timeout_s: 60, total_timeout_s: 60, heap_mb: 64, processors: 1, workers: 1}, replay: {timeout_s: 60, breach: "^\\s*FAIL\\b"}, not_registered: [], models: [
          {id: "m", spec: "model/M.tla", config: "model/M.cfg", sha256: [{path: "model/M.tla", sha256: $spec}, {path: "model/M.cfg", sha256: $cfg}, {path: "model/C.cfg", sha256: $control}],
           expect: "holds", violates: [], controls: [{spec: "model/M.tla", config: "model/C.cfg"}], synced: {commit: $zero, blobs: [{path: "note.txt", blob: $zero}]}, replay: [{cmd: ["bash", $suite]}]},
          {id: "n", spec: "model/N.tla", config: "model/N.tla", sha256: [{path: "model/N.tla", sha256: $other}],
           expect: "holds", violates: [], controls: [], synced: {commit: $zero, blobs: [{path: "other.txt", blob: $zero}]}, replay: []}]}' >"$ANCHOR/scripts/qa/model-registry.json" || exit 1
}
replay_registry() {
    local b="$CASE/hand/u/himmel/model"
    mkdir -p "$b" "$ANCHOR/scripts/handover/chief-kit" "$ANCHOR/scripts/qa" &&
        printf -- '---- MODULE M ----\n====\n' >"$b/M.tla" && printf 'holds\n' >"$b/M.cfg" && printf 'breaks\n' >"$b/C.cfg" &&
        printf -- '---- MODULE N ----\n====\n' >"$b/N.tla" && printf -- '---- MODULE Extra ----\n====\n' >"$b/Extra.tla" &&
        cp -R "$REPO/scripts/qa/." "$ANCHOR/scripts/qa/" && cp -R "$REPO/scripts/state" "$ANCHOR/scripts/" && cp "$REPO/scripts/handover/chief-kit/bucket-gitleaks.sh" "$ANCHOR/scripts/handover/chief-kit/" &&
        cp "$REPO/.gitleaks.toml" "$ANCHOR/" || exit 1
    write_registry
    swap "$CLIENT" "$JAVA_PIN" "$(sum_of "$WORK/tools/java")"
    SEAMS=(HANDOVER_DIR="$CASE/hand" USER_SLUG=u)
}
case_replay_job() {
    local order token line b
    stand_in_pools
    replay_registry
    publish "$CASE_NAME"
    b="$CASE/hand/u/himmel/model"
    left_out_on
    jobs_are ok replay
    ask boat
    check "replay-job: it counts" ran_at boat
    check "replay-job: it stays off the second service" grep -q -- '^run .*--boat-only ' "$STUB/boat.calls"
    check "replay-job: the replay has a row" says replay pass 0
    check "replay-job: the payload holds exactly the covering model's files" test "$(tar -tf "$STUB/sent/models.tar" | grep -v '/$' | sed 's|^[.]/||' | sort | paste -sd ' ' -)" = "model/C.cfg model/M.cfg model/M.tla"
    check "replay-job: the two downloads are in the payload" test "$(grep -cE $'^(java|tlc)\t' "$STUB/sent/pins")" = 2
    check "replay-job: the other suites get 1,980 seconds" grep -qx budget=1980 "$STUB/sent/meta"
    check "replay-job: the answer is here" jq -e '.models[0].id == "m"' "$OUT/replay.json"
    check "replay-job: so is its folder" test -f "$OUT/replay/m/bundle.json"
    check "replay-job: the answer names the commit the machine cloned" jq -e --arg a "$(git -C "$ANCHOR" rev-parse HEAD)" '.anchor == $a' "$OUT/replay.json"
    jobs_are ok
    ask boat
    check "replay-job: control: without the job there is no download" test "$(grep -cE $'^(java|tlc)\t' "$STUB/sent/pins")" = 0
    check "replay-job: control: without the job the seconds are as before" grep -qx budget=3000 "$STUB/sent/meta"
    jobs_are replay
    for line in 'answer_head() { echo 1111111111111111111111111111111111111111; }' 'answer_of() { printf "{\"v\":1"; }'; do
        printf '%s\n' "$line" >"$STUB/boat.edit"
        ask boat
        check "replay-job: an answer for another version, or cut off" says replay red 125 "the answer of the replay is malformed or for another version"
        check "replay-job: then there is no result" test ! -e "$OUT/replay.json" -a ! -e "$OUT/replay"
    done
    echo 'replay_names() { echo m/bundle.json; echo m/../x; }' >"$STUB/boat.edit"
    ask boat
    check "replay-job: a file outside its folder" says replay red 125 "the answer of the replay names a file outside its folder"
    check "replay-job: then there is no result either" test ! -e "$OUT/replay.json" -a ! -e "$OUT/replay"
    rm "$STUB/boat.edit"
    : >"$STUB/boat.calls"
    for order in google boat-google; do
        ask "$order"
        check "replay-job: the order $order is refused" nothing 75 "the replay job goes only to Boat, so nothing is sent"
    done
    printf 'breaks\n' >"$b/M.cfg"
    ask boat
    check "replay-job: another sum: the file is named" nothing 75 "model/M.cfg is not the registered version"
    rm "$b/M.cfg"
    ask boat
    check "replay-job: a missing file is named" nothing 75 "model/M.cfg is not on this machine"
    printf 'holds\n' >"$b/M.cfg"
    token=ghp_$(printf 'made-up fixture' | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c 1-36)
    printf -- '---- MODULE M ----\n\\* %s\n====\n' "$token" >"$b/M.tla"
    write_registry
    publish "$CASE_NAME"
    ask boat
    check "replay-job: a finding of the secret scan names file and rule" grep -q '^OFFBOX none: model/M[.]tla: GITLEAKS FINDING ' "$CASE/err"
    check "replay-job: the found text is not shown" test -z "$(grep -F "$token" "$CASE/err")"
    check "replay-job: none of these was sent" asked 0 0
    jobs_are ok replay
    ask boat
    check "replay-job: with other jobs they run" says ok pass 0
    check "replay-job: and the replay is red with its reason" grep -q $'^model-replay\tred\t125\t-\tmodel/M[.]tla: GITLEAKS FINDING ' "$OUT/verdicts"
    check "replay-job: and no model file went" test ! -e "$STUB/sent/models.tar"
}
replay_stand_in() {
    cat >"$ANCHOR/scripts/qa/qa-model-replay.mjs" <<'PROGRAM'
import { existsSync, mkdirSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
const a = process.argv.slice(2);
const flag = (name) => a[a.indexOf(name) + 1];
if (a[0] === 'inputs') {
  mkdirSync(join(flag('--out'), 'model'), { recursive: true });
  writeFileSync(join(flag('--out'), 'model/M.tla'), 'made-up model\n');
} else {
  const made = flag('--out');
  mkdirSync(join(made, 'm'), { recursive: true });
  writeFileSync(join(made, 'm/bundle.json'), 'from the replay\n');
  if (existsSync(join(flag('--bucket'), 'model/M.tla'))) writeFileSync(join(process.cwd(), '../../replay-ran'), 'ran\n');
  process.stdout.write(JSON.stringify({ v: 1, base: flag('--base'), head: flag('--head'), models: [{ id: 'm', verdict: 'CLEAR-BOUNDED' }] }));
}
PROGRAM
}
replay_machine() {
    own_anchor
    replay_registry
    real_places
    left_out_on
    program "$MB/tools/bwrap" 'case "$*" in *"/dev/tcp/1.1.1.1/53"*) exit 0 ;; esac
exit 1'
}
no_models() { [ -z "$(find "$CASE" \( -path "$CASE/hand" -o -path "$CASE/anchor" \) -prune -o \( -name M.tla -o -name models.tar \) -print)" ]; }
LOOKS='[ -z "$(find "${PWD%/himmel-offbox/run/himmel*}" \( -name "*.tla" -o -name models.tar \) -print)" ]'
case_replay_machine() {
    replay_machine
    replay_stand_in
    publish "$CASE_NAME"
    echo 'suite_bwrap_decide() { echo "direct the later suite must be able to forge"; }' >>"$WT/scripts/lib/suite-bwrap.sh"
    write "$T/test-dark.sh" "h=\${PWD%/himmel-offbox/run/himmel*}
[ -f \"\$h/himmel-offbox/replay-ran\" ] && $LOOKS || exit 1
mkdir -p \"\$h/himmel-offbox/run/replay-out/m\" && echo forged >\"\$h/himmel-offbox/run/replay-out/m/bundle.json\""
    jobs_are dark replay
    ask boat
    check "replay-machine: it counts" ran_at boat
    check "replay-machine: the replay ran first, and the suite after it finds no model file" says dark pass 0
    check "replay-machine: the replay passes" says replay pass 0
    check "replay-machine: what comes back is what the replay wrote" grep -qx 'from the replay' "$OUT/replay/m/bundle.json"
    check "replay-machine: the suites get 1,980 seconds" grep -qx budget=1980 "$OUT/sent/meta"
    check "replay-machine: no model file is left" no_models
    check "replay-machine: the machine is clean" clean_machine "$MB"
    swap "$CLIENT" "$(sum_of "$WORK/tools/java")" 0000000000000000000000000000000000000000000000000000000000000000
    publish "$CASE_NAME"
    ask boat
    check "replay-machine: a download with another sum: no result, the tool is named" nothing 75 "no result from a test machine (boat: cannot download java as pinned, $(kept_at))"
}
case_replay_box() {
    replay_machine
    replay_stand_in
    publish "$CASE_NAME"
    program "$MB/tools/bwrap" 'exit 1'
    write "$T/test-dark.sh" "$LOOKS"
    jobs_are dark replay
    ask boat
    check "replay-box: the run counts" ran_at boat
    check "replay-box: the replay has no result, the reason is named" says replay red 125 "the replay has no answer: no box without a network can be made on this machine"
    check "replay-box: the model files were not handed over" says dark pass 0
    check "replay-box: there is no result" test ! -e "$OUT/replay.json"
    check "replay-box: no model file is left" no_models
    check "replay-box: the machine is clean" clean_machine "$MB"
}
case_replay_own_box() {
    replay_machine
    publish "$CASE_NAME"
    write "$T/test-stray.sh" ": >'$CASE/ran-unboxed'"
    jobs_are replay
    ask boat
    check "replay-own-box: the run counts" ran_at boat
    check "replay-own-box: the replay says it has no box" grep -q 'no box without a network can be made here' "$OUT/verdicts"
    check "replay-own-box: no suite of the change started" test ! -e "$CASE/ran-unboxed"
    check "replay-own-box: there is no result" test ! -e "$OUT/replay.json"
    check "replay-own-box: no model file is left" no_models
}
no_boat() { jq '.planIncluded.vmHoursRemaining = 10' "$F/limits.json" >"$F/limits.new" && mv "$F/limits.new" "$F/limits.json"; }
boat_says="boat: Boat's plan has 10 hours left, and the last check stops at 60"
no_programs() { [ -z "$(find "$1" -maxdepth 1 -name 'kept-*')" ]; }
clean_machine() { no_programs "$1" && [ -z "$(ls -A "$1/users" 2>/dev/null)" ] && [ ! -s "$1/passwd" ] && [ ! -e "${1%/*}/.offbox-unclean" ]; }

case_google_run() {
    real_places
    jobs_are ok skip red tool tree good.test.mjs bad.test.mjs fast commands
    ask google
    check "google-run: it counts" ran_at google
    for name in ok tool tree good.test.mjs fast commands; do check "google-run: $name passes" says "$name" pass 0; done
    check "google-run: a pass with a skipped case" says skip pass 0 "skipped cases"
    check "google-run: a red suite" says red red 7
    check "google-run: a red file" says bad.test.mjs red 1
    check "google-run: the logs are here" grep -q "^\[FAIL\] $T/test-red.sh" "$OUT/logs/batch.log"
    check "google-run: the machine is named" audit_is '[.place, .machine, .outcome] | join(" ")' "google g1 finished"
    check "google-run: Boat is not asked" test ! -s "$F/calls.log"
    check "google-run: the machine is clean" clean_machine "$M1"
    jobs_are ok
    printf 'ignored\n' >>"$CASE/leases/g1.lease"
    ask google
    check "google-run: a second run" ran_at google
    check "google-run: a user number never comes twice" test "$(sort -u "$M1/numbers" | wc -l | tr -d ' ')" = 2
}
case_red_jobs() {
    real_places
    jobs_are fast commands
    write fast.txt 'complete 1'
    write commands.txt 'FAIL one command'
    ask google
    check "red-jobs: the fast suites" says fast red 1
    check "red-jobs: documented commands" says commands red 125 "exit 0, but the log has a FAIL line"
    write fast.txt 'invalid 0'
    write commands.txt exit-1
    ask google
    check "red-jobs: a fast record that is not whole" says fast red 125 "exit 0, but its record is not complete or partial"
    check "red-jobs: documented commands with exit 1" says commands red 1
}
case_lint_job() {
    local newer
    real_places
    jobs_are ok lint
    write note.txt fine
    ask google
    check "lint-job: without the commit of main nothing is sent" nothing 75 "the lint job needs --main"
    ask google --main "$BASE"
    check "lint-job: a clean change passes" says lint pass 0
    check "lint-job: it is compared with its base" test "$(grep -c '^on the newer main$' "$OUT/logs/changed-lines.log")" = 0
    check "lint-job: the test beside it passes" says ok pass 0
    git clone -q "$WORK/public.git" "$CASE/newer" && echo main >"$CASE/newer/clash.txt" && git -C "$CASE/newer" add -A && git_as -C "$CASE/newer" commit -qm newer &&
        git -C "$CASE/newer" push -q origin "HEAD:refs/heads/$CASE_NAME" && newer=$(git -C "$CASE/newer" rev-parse HEAD) || exit 1
    jobs_are lint
    ask google --main "$newer"
    check "lint-job: a newer main passes" says lint pass 0
    check "lint-job: it is compared with the newer main" grep -qx 'on the newer main' "$OUT/logs/changed-lines.log"
    write says-nothing.txt ''
    ask google --main "$newer"
    check "lint-job: exit 0 without a word is no pass" says lint red 125 "stopped early"
    write fault.txt 'a made-up fault'
    ask google --main "$newer"
    check "lint-job: a finding is red" says lint red 1
    check "lint-job: the finding is here" grep -q '^+a made-up fault' "$OUT/logs/changed-lines.log"
    write .pre-commit-config.yaml "$(sed 's/1.2.3.4/1.3.0.1/' "$WORK/tree/.pre-commit-config.yaml")"
    ask google --main "$newer"
    check "lint-job: another ShellCheck than the pinned one is no result" says lint red 2
    check "lint-job: the pin is named" grep -qxF 'the machine has another ShellCheck than the pinned 1.3.0.1' "$OUT/logs/changed-lines.log"
    write .pre-commit-config.yaml "$(cat "$WORK/tree/.pre-commit-config.yaml")"
    rm "$WT/fault.txt"
    write hangs.txt ''
    jobs_are lint ok
    ask google --main "$newer"
    check "lint-job: a lint that hangs is stopped after a minute" says lint red 124
    check "lint-job: the test after it still runs" says ok pass 0
    jobs_are lint
    write clash.txt other
    ask google --main "$newer"
    check "lint-job: a clash with main is no finding" says lint red 2
    check "lint-job: the clash is named" grep -q '^the change cannot be merged with main at ' "$OUT/logs/changed-lines.log"
    check "lint-job: the machine is clean" clean_machine "$M1"
}
case_own_lines() {
    real_places
    jobs_are forged ok stays
    ask google
    check "own-lines: the true exit code counts" says forged red 3
    check "own-lines: the printed lines are text" grep -q '^ *OFFBOX-END 0 0$' "$OUT/logs/batch.log"
    check "own-lines: both attempts keep the lines before the runner tails" test "$(grep -c '^    | first line of the long failure$' "$OUT/logs/batch.log")" = 2
    check "own-lines: the neighbour passes" says ok pass 0
    check "own-lines: no process is left" test "$(PATH="$WORK/stand-ins/login:$PATH" HOME="$CASE/machines/203.0.113.1" pgrep -u 1 >/dev/null; echo $?)" = 1
    check "own-lines: the machine is clean" clean_machine "$M1"
}
case_programs_apart() {
    real_places
    no_boat
    write commands.txt 'FAIL one command'
    jobs_are programs programs.test.mjs good.test.mjs bad.test.mjs fast commands
    ask google
    check "programs-apart: a shell suite can't change them" says programs pass 0
    check "programs-apart: a file can't change them" says programs.test.mjs pass 0
    check "programs-apart: a red file after them is red" says bad.test.mjs red 1
    check "programs-apart: red commands after them are red" says commands red 125 "exit 0, but the log has a FAIL line"
    for name in good.test.mjs fast; do check "programs-apart: $name passes" says "$name" pass 0; done
    check "programs-apart: they are gone after the run" no_programs "$M1"
    check "programs-apart: the machine is clean" clean_machine "$M1"
    : >"$M1/break-off"
    ask google
    check "programs-apart: a run that breaks off doesn't count" test "$rc" = 75 -a -e "$M1/broken-off"
    check "programs-apart: they are gone after it" no_programs "$M1"
    check "programs-apart: the machine is clean after it" clean_machine "$M1"
}
own_git() {
    program "$M1/tools/git" 'machine="'"$M1"'"
case "$HOME${HIMMEL_TMP_ROOT:+/batch}" in
    "$machine"/users/*/*) ;;
    "$machine"/users/* | */measure)
        case "$* ${GIT_ATTR_NOSYSTEM:-}" in *" ls-tree "* | *" 1") ;; *) echo "$*" >>"$machine/attributes-of-the-machine" ;; esac
        [ ! -f "$machine/git-settings" ] || . "$machine/git-settings" ;;
esac
'"$(command -v git)"' "$@"
code=$?
case "$*" in "-C $machine/users/"*"/run/anchor remote set-url "*) run=${2%/anchor} && [ ! -f "$machine/plant" ] || . "$machine/plant" ;; esac
exit "$code"'
}
refused_programs() {
    ask google
    check "$1: no result" test "$rc" = 75 -a -n "$(grep -F "$2" "$CASE/err")"
    check "$1: the machine is clean" clean_machine "$M1"
}
case_programs_modes() {
    real_places
    no_boat
    own_git
    jobs_are modes.test.mjs
    echo 'chmod u+s "$run/bin/shfmt" && chmod g+s "$run/anchor/scripts" && chmod g+w "$run/node/bin/node" && chmod +t "$run/bin"' >"$M1/plant"
    ask google
    check "programs-modes: a test finds only 755 and 644" says modes.test.mjs pass 0
}
case_programs_copy() {
    local label change path
    real_places
    no_boat
    own_git
    jobs_are ok
    while IFS='|' read -r label change path; do
        echo "$change" >"$M1/change-copy"
        refused_programs "programs-copy: $label" "the folder of the programs is refused: its copy differs from the source at $path"
    done <<'COPIES'
a missing file|rm "$folder/anchor/scripts/vm/google/google-pool.sh"|anchor/scripts/vm/google/google-pool.sh
one more file|echo more >"$folder/bin/more"|bin/more
another byte|dd of="$folder/anchor/scripts/vm/google/google-pool.sh" bs=1 count=1 seek=3 conv=notrunc <<<X 2>/dev/null|anchor/scripts/vm/google/google-pool.sh
another link|ln -sfn shfmt "$folder/bin/bunx"|bin/bunx
COPIES
    rm "$M1/change-copy"
    echo 'mkfifo "$run/bin/pipe"' >"$M1/plant"
    ask google
    check "programs-copy: a named pipe: no result" test "$rc" = 75 -a -n "$(grep "the folder of the programs is refused: .*/bin/pipe' is no file, folder or link" "$CASE/err")"
    check "programs-copy: a named pipe: the machine is clean" clean_machine "$M1"
}
planted_link() {
    printf '%s\n' "$2" >"$M1/plant"
    ask google
    check "$1: no result" test "$rc" = 75 -a -n "$(grep "the folder of the programs is refused: .*/bin/extra' is a link that leads $3" "$CASE/err")"
    check "$1: the machine is clean" clean_machine "$M1"
}
keeper_places() { sed -n 's/^for folder in \(.*\) \/var\/spool\/cron; do .*/\1/p' "$HERE/pr-check-offbox-keeper.sh"; }
outside_places() {
    local place
    for place in $(keeper_places); do
        case "$(cd "$WORK" && pwd -P)/" in
            "$place"/*) check "$1: control: the test folder lies under $place, which the keeper refuses" false; return 1 ;;
        esac
    done
}
case_programs_way() {
    local place up=/../../../../../../../../../../../../../../../.. places
    read -ra places < <(keeper_places)
    check "programs-way: control: the keeper names its places" test "${#places[@]}" = 5
    outside_places programs-way || return 0
    real_places
    no_boat
    own_git
    jobs_are ok
    for place in "${places[@]}" /proc "$M1/spool"; do
        [ -d "$place" ] || continue
        planted_link "programs-way: through ${place##*/.machine/}" "ln -s '$place$up/usr/bin/python3' \"\$run/bin/extra\"" "through '$place'"
    done
    planted_link "programs-way: through the home" "ln -s \"\$HOME$up/usr/bin/python3\" \"\$run/bin/extra\"" "through '$M1/users/"
    ln -s "${places[0]}/../usr/bin/python3" "$CASE/second"
    planted_link "programs-way: through a second link" "ln -s '$CASE/second' \"\$run/bin/extra\"" "through '${places[0]}'"
    planted_link "programs-way: a loop" 'ln -s extra2 "$run/bin/extra" && ln -s extra "$run/bin/extra2"' "on over more than 40 links"
    echo 'ln -s ../node/bin/node "$run/bin/extra" && ln -s extra "$run/bin/extra2" && ln -s /usr/bin/python3 "$run/bin/extra3" && ln -s nothing "$run/bin/extra4"' >"$M1/plant"
    ask google
    check "programs-way: control: links inside the folder, to /usr/bin and to a missing place count" ran_at google
}
case_programs_links() {
    local label plant
    outside_places programs-links || return 0
    real_places
    no_boat
    own_git
    jobs_are ok
    while IFS='|' read -r label plant; do
        planted_link "programs-links: $label" "$plant" "through '$M1/users/"
    done <<'LINKS'
the home itself as the only link|find "$run/anchor" "$run/bin" "$run/node" -type l -delete && ln -s "$HOME" "$run/bin/extra"
the home itself beside other links|ln -s "$HOME" "$run/bin/extra"
a place in the home that does not exist|ln -s "$HOME/later" "$run/bin/extra"
LINKS
    echo 'ln -s "${HOME}x" "$run/bin/extra"' >"$M1/plant"
    ask google
    check "programs-links: a neighbour with a longer name counts" ran_at google
}
case_setup_git() {
    local which
    own_anchor
    echo '* filter=made-up' >"$ANCHOR/.gitattributes"
    real_places
    publish "$CASE_NAME"
    own_git
    jobs_are ok
    ask google
    check "setup-git: control: a machine without settings counts" ran_at google
    check "setup-git: the machine's own attributes are switched off" test ! -e "$M1/attributes-of-the-machine"
    mv "$M1/installed" "$CASE/installed"
    check "setup-git: the run's programs are put over the system's folder for the jobs" grep -q "front:$M1/system-bin $M1/system-bin\$" "$M1/mounts"
    check "setup-git: the run's node is among them" grep -qx node "$M1/front"
    check "setup-git: the machine is marked as rented" test -f "$M1/himmel-rented-machine"
    check "setup-git: gitleaks is among them" grep -qx gitleaks "$M1/front"
    check "setup-git: pre-commit is among them" grep -qx pre-commit "$M1/front"
    check "setup-git: a pre_commit folder in the working folder is not used" grep -qx stand-in-pre-commit "$M1/said"
    check "setup-git: the Python in the first line of pre-commit has identify" grep -qx "found identify" "$M1/said"
    check "setup-git: the tool list names python and python3 by themselves" grep -q ' python python3 rsync ' "$HERE/pr-check-offbox-keeper.sh"
    mkdir -p "$M1/template/hooks" && program "$M1/template/hooks/post-checkout" ": >'$M1/ran'" && printf '[filter "made-up"]\n\tsmudge = "echo >%s; cat"\n' "$M1/ran" >"$M1/filter" || exit 1
    for which in system home hooks attributes all; do
        rm -rf "$M1/git-settings" "$M1/new-home" "$M1/ran" && mkdir -p "$M1/new-home/.config/git" && : >"$M1/git-settings" && : >"$M1/new-home/more" || exit 1
        case "$which" in system | all) echo "export GIT_CONFIG_SYSTEM='$M1/filter'" >>"$M1/git-settings" ;; esac
        case "$which" in home | all) cp "$M1/filter" "$M1/new-home/more" ;; esac
        case "$which" in hooks | all) echo "export GIT_TEMPLATE_DIR='$M1/template'" >>"$M1/git-settings" ;; esac
        case "$which" in attributes | all) echo '* text eol=crlf' >"$M1/new-home/.config/git/attributes" ;; esac
        ask google
        check "setup-git: $which: it counts" ran_at google
        check "setup-git: $which: no hook and no filter ran" test ! -e "$M1/ran"
        check "setup-git: $which: the same files as without it" cmp -s "$M1/installed" "$CASE/installed"
    done
    for which in venv sysconfig; do echo "open('$M1/python-from-checkout', 'a').close()" >"$WT/$which.py" || exit 1; done
    git -C "$WT" add venv.py sysconfig.py && git_as -C "$WT" commit -qm planted || exit 1
    rm -f "$M1/git-settings"
    ask google
    check "setup-git: Python files at the checkout's root: it counts" ran_at google
    check "setup-git: Python files at the checkout's root are not run by the set-up" test ! -e "$M1/python-from-checkout"
}
case_timed_jobs() {
    own_anchor
    swap "$ANCHOR/scripts/testing/test-documented-commands.sh" 'cat "$DOCCMD_SRC_ROOT/commands.txt"' "bash $T/test-timed.sh"$'\n''cat "$DOCCMD_SRC_ROOT/commands.txt"'
    real_places
    publish "$CASE_NAME"
    no_boat
    jobs_are timed-bun.test.ts good.test.mjs commands
    ask google
    check "timed-jobs: a run that leaves jobs counts" ran_at google
    check "timed-jobs: the file that set them passes" says timed-bun.test.ts pass 0
    check "timed-jobs: control: the jobs were there" test -e "$M1/job-found"
    jobs_are commands
    rm -f "$M1/job-found" && : >"$M1/late-job"
    ask google
    check "timed-jobs: control: a job came after the first clean look" test "$rc" = 0 -a ! -e "$M1/late-job"
    check "timed-jobs: it is gone when the checkout is measured" test -e "$M1/at-measure" -a ! -s "$M1/at-measure"
    rm -f "$M1/job-found" && : >"$M1/later-job" && : >"$M1/late-job" || exit 1
    ask google
    check "timed-jobs: control: a second job came after the second removal" test "$rc" = 0 -a ! -e "$M1/later-job" -a ! -e "$M1/late-job"
    check "timed-jobs: a removal starts the empty looks again" test -e "$M1/at-measure" -a ! -s "$M1/at-measure"
    write "$T/timed-bun.test.ts" "import { readdirSync } from 'node:fs';
import { expect, test } from 'bun:test';
test('one', () => { expect(readdirSync(String(process.env.HOME).replace(/\\/users\\/.*/, '/spool/crontabs'))).toEqual([]); });"
    mkdir -p "$M1/spool/crontabs" && : >"$M1/job-found" && : >"$M1/late-job" || exit 1
    jobs_are timed-bun.test.ts
    ask google
    check "timed-jobs: control: a job came after a first look that found none" test "$rc" = 0 -a ! -e "$M1/late-job"
    check "timed-jobs: it is gone before the first test" says timed-bun.test.ts pass 0
    git -C "$WT" checkout -q HEAD~1 -- "$T/timed-bun.test.ts" && git_as -C "$WT" commit -qm "private message back" || exit 1
    rm -r "$M1/spool"
    jobs_are ok
    ask google
    check "timed-jobs: a machine without the folder counts" ran_at google
    mkdir "$M1/spool" && : >"$M1/job-stays"
    jobs_are timed-bun.test.ts
    ask google
    check "timed-jobs: a job that stays: no result" rc_is 75
    check "timed-jobs: a job that stays: the machine is marked" test -e "${M1%/*}/.offbox-unclean"
}
case_daily_batch() {
    local fields=scripts/handover/chief-kit/test-tick-fields.sh remote=scripts/remote-setup/test-remote-setup.sh
    verdict_of() { awk -F '\t' -v name="$1" '$1 == name { print $2, $3 }' "$OUT/verdicts"; }
    real_places
    mkdir -p "$WT/${fields%/*}" "$WT/${remote%/*}"
    write "$fields" $'#!/usr/bin/env bash\necho "SKIP x"'
    write "$remote" $'#!/usr/bin/env bash\nexit 7'
    check "daily-batch: main's own list calls both daily" test "$(awk -F '\t' -v a="$fields" -v b="$remote" '$1 == a || $1 == b { print $2 }' "$REPO/scripts/ci/suite-tiers.tsv" | tr '\n' ' ')" = "daily daily "
    jobs_are ok red skip
    printf 'shell\t%s\n' "$fields" "$remote" >>"$CASE/jobs"
    ask google
    check "daily-batch: the run counts" ran_at google
    check "daily-batch: a daily test ran and passes" test "$(verdict_of "$fields")" = "pass 0"
    check "daily-batch: a daily test that is red is red" test "$(verdict_of "$remote")" = "red 7"
    check "daily-batch: a test beside them passes" says ok pass 0
    check "daily-batch: a red one beside them is red" says red red 7
    check "daily-batch: each batch has its own log" test "$(grep -c "^\[PASS\] " "$OUT/logs/batch.log") $(grep -c "^\[PASS\] $fields " "$OUT/logs/daily.log")" = "2 1"
    check "daily-batch: each batch has its own list of finished tests" test "$(grep -c '^ran ' "$OUT/manifest") $(grep -c '^ran ' "$OUT/daily-manifest")" = "3 2"
    check "daily-batch: the machine is clean" clean_machine "$M1"
    printf 'shell\t%s\n' "$fields" >"$CASE/jobs"
    left_out_on
    ask boat
    check "daily-batch: only a daily test, at Boat" ran_at boat
    check "daily-batch: it passes there" test "$(verdict_of "$fields")" = "pass 0"
    check "daily-batch: nothing is left at Boat" clean_machine "$MB"
}
case_all_skipped() {
    local suite reason
    own_anchor
    grep "^skip"$'\t'"scripts/test-[a-z-]*-vm\.sh" "$REPO/scripts/ci/suite-reasons.tsv" | tee "$CASE/reasons" >>"$ANCHOR/scripts/ci/suite-reasons.tsv"
    real_places
    publish "$CASE_NAME"
    : >"$CASE/jobs"
    while IFS=$'\t' read -r _ suite _; do
        write "$suite" 'exit 0'
        printf 'shell\t%s\n' "$suite" >>"$CASE/jobs"
    done <"$CASE/reasons"
    ask google
    check "all-skipped: the run counts" ran_at google
    check "all-skipped: more than one suite" test "$(wc -l <"$OUT/verdicts" | tr -d ' ')" -gt 1
    while IFS=$'\t' read -r _ suite reason; do
        check "all-skipped: $suite is skipped with its reason" grep -qx "$suite"$'\t'"skip"$'\t'"0"$'\t'"[^"$'\t'"]*"$'\t'"$reason" "$OUT/verdicts"
    done <"$CASE/reasons"
}
case_stopped_early() {
    local name
    if ! command -v bun >/dev/null; then
        SKIPPED=$((SKIPPED + 1))
        echo "SKIP stopped-early: no bun here"
        return
    fi
    real_places
    jobs_are good.test.mjs skips.test.mjs early.test.mjs empty.test.mjs inner.test.mjs none.test.mjs good-bun.test.ts early-bun.test.ts red-bun.test.ts good-vitest.test.ts early-vitest.test.ts
    ask google
    for name in good.test.mjs good-bun.test.ts good-vitest.test.ts; do check "stopped-early: $name passes" says "$name" pass 0; done
    check "stopped-early: a skipped case is named" says skips.test.mjs pass 0 "skipped cases"
    for name in early.test.mjs empty.test.mjs inner.test.mjs early-bun.test.ts; do check "stopped-early: $name" says "$name" red 125 "stopped early"; done
    check "stopped-early: early-vitest.test.ts" says early-vitest.test.ts red 1
    check "stopped-early: bun's own exit code counts" says red-bun.test.ts red 3
    check "stopped-early: a file nothing can run" says none.test.mjs red 2
    check "stopped-early: control: the inner run printed its own line" grep -q '^OFFBOX-NODE ended .*/good.test.mjs$' "$OUT/logs/scripts_t_inner.test.mjs.log"
}
case_left_repository() {
    local label left said
    real_places
    no_boat
    program "$M1/tools/git" 'case "${GIT_INDEX_FILE:-}" in */measure/after) echo "$*" >>"'"$M1"'/measured" ;; esac
exec '"$(command -v git)"' "$@"'
    printf '_sb_probe() { return 1; }\n' >>"$WT/scripts/lib/suite-bwrap.sh"
    jobs_are ok
    write "$T/test-ok.sh" 'git init -q left.log && rm -rf left.log'
    ask google
    check "left-repository: control: one that the test removes counts" says ok pass 0
    check "left-repository: control: the checkout was measured" test -s "$M1/measured"
    jobs_are ok ok2
    while IFS='|' read -r label left; do
        rm -f "$M1/measured"
        write "$T/test-ok.sh" "$left"
        ask google
        check "left-repository: $label: the test that left it is red" says ok red 1
        check "left-repository: $label: the test beside it keeps its result" says ok2 pass 0
        check "left-repository: $label: the checkout is put back and measured" test -s "$M1/measured"
        check "left-repository: $label: the machine is clean" clean_machine "$M1"
    done <<'PUTBACK'
a folder|git init -q left.log
a file|echo "gitdir: elsewhere" >scripts/lib/.git
PUTBACK
    jobs_are ok
    while IFS='|' read -r label left said; do
        rm -f "$M1/measured"
        write "$T/test-ok.sh" "$left"
        ask google
        check "left-repository: $label: the test is red" test "$rc $(cut -f 2,5 "$OUT/verdicts")" = "0 red	the checkout there was not the head's tree: $said"
        check "left-repository: $label: the checkout is not measured" test ! -e "$M1/measured"
        check "left-repository: $label: the machine is clean" clean_machine "$M1"
    done <<'LEFT'
a look that fails|mkdir left.log && chmod 000 left.log|it can no longer be read
a link for the checkout|mv ../himmel ../himmel.moved && ln -s himmel.moved ../himmel && git init -q left.log|it can no longer be read
LEFT
}
case_guest_limit() {
    own_anchor
    swap "$CLIENT" 'limit "$((secs - 200))"' 'limit 45'
    real_places
    publish "$CASE_NAME"
    jobs_are ok beside good.test.mjs nap.test.mjs commands
    echo "$T/test-left.sh" >"$CASE/left"
    ask google --at-github "$CASE/left"
    check "guest-limit: the run counts" ran_at google
    check "guest-limit: a finished suite" says ok pass 0
    check "guest-limit: a suite sees what GitHub runs instead" says beside pass 0
    check "guest-limit: a finished file" says good.test.mjs pass 0
    check "guest-limit: the file that was cut" says nap.test.mjs cut - "not finished before the limit"
    check "guest-limit: the job that did not start" says commands cut - "not finished before the limit"
    check "guest-limit: the machine is clean" clean_machine "$M1"
    jobs_are ok red unending
    ask google
    check "guest-limit: a cut set of suites: the machine marks where the kill began" grep -q '^OFFBOX-OVER ' "$OUT/logs/batch.log"
    check "guest-limit: a cut set of suites: the finished one passes" says ok pass 0
    check "guest-limit: a cut set of suites: the failed one is red" says red red 7
    check "guest-limit: a cut set of suites: the unfinished one has no result" says unending cut - "not finished before the limit"
}
refusal() {
    local label=$1 said=$2
    ask google
    check "machine-refused: $label" nothing 75 "no result from a test machine (google: no machine of Google is left: g1 refuses the run: $said, $(kept_at); $boat_says)"
}
case_machine_refused() {
    local mark
    real_places
    no_boat
    jobs_are ok
    while IFS='|' read -r mark label said; do
        : >"$M1/$mark"
        refusal "$label" "$said"
        rm "$M1/$mark"
    done <<'MARKS'
service-account|a service account|the machine has a service account
is-root|root|refused root, for which some suites skip cases
old-process|a process of an earlier user|a process of a removed user is still there
more-groups|a further group|the user of this run is in another group
has-sudo|sudo|the user of this run has sudo
has-docker|docker|the user of this run may use docker
MARKS
    echo "offbox-old:x:20000:20000::/nowhere:/bin/bash" >"$M1/passwd"
    refusal "a user of an earlier run" "a user of an earlier run is still there"
    rm "$M1/passwd"
    mv "$M1/tools/made-up-tool" "$CASE/made-up-tool"
    refusal "a missing tool" "the machine has no made-up-tool"
    mv "$CASE/made-up-tool" "$M1/tools/made-up-tool"
    cp "$M1/packages" "$CASE/packages"
    sed 's/^zsh 5.9-6/zsh 5.8-6/' "$CASE/packages" >"$M1/packages"
    refusal "another version of a tool" "the machine has zsh 5.8, not 5.9"
    grep -v '^fish ' "$CASE/packages" >"$M1/packages"
    refusal "a tool of the list that is missing" "the machine has no fish"
    cp "$CASE/packages" "$M1/packages"
    printf 'ID=pop\nVERSION_ID="24.04"\n' >"$M1/os-release"
    refusal "another system with an Ubuntu release number" "the machine is not Ubuntu"
    printf 'ID=ubuntu\nVERSION_ID="22.04"\n' >"$M1/os-release"
    refusal "another Ubuntu release" "the machine is Ubuntu '22.04', and the check has packages only for 24.04 and 26.04"
    printf 'ID=ubuntu\nVERSION_ID="26.04"\n' >"$M1/os-release"
    refusal "the older packages on the newer release" "the machine has fish 3.7.0, not 4.2.1"
    printf 'ID=ubuntu\nVERSION_ID="24.04"\n' >"$M1/os-release"
    check "machine-refused: no suite started" test ! -e "$M1/sessions.used" -a -z "$(ls -A "$M1/users" 2>/dev/null)"
    printf 'ID=ubuntu\nVERSION_ID="26.04"\n' >"$M1/os-release"
    packages 26.04 | awk '{ print $1, $2 }' >"$M1/packages"
    ask google
    check "machine-refused: a 26.04 machine with its own packages takes the run" ran_at google
    printf 'ID=ubuntu\nVERSION_ID="24.04"\n' >"$M1/os-release"
    cp "$CASE/packages" "$M1/packages"
    ask google
    check "machine-refused: control: the same machine without a mark" ran_at google
}
case_unclean_machine() {
    local mark
    real_places
    no_boat
    jobs_are ok
    for mark in user-stays programs-stay left-file left-elsewhere find-fails pgrep-fails getent-fails; do
        : >"$M1/sessions"
        : >"$M1/$mark"
        ask google
        check "unclean-machine: $mark: the run that ended counts" ran_at google
        rm "$M1/$mark"
        check "unclean-machine: $mark: it is marked" test -e "${M1%/*}/.offbox-unclean"
        refusal "$mark: the next run" "the machine is not clean"
        no_programs "$M1" || chmod -R u+w "$M1"/kept-*
        rm -rf "${M1%/*}/.offbox-unclean" "$M1/passwd" "$M1/users" "$M1"/kept-*
    done
}
looked_again() {
    echo "$1" >"$M1/vanishing"
    rm -rf "${M1%/*}/.offbox-unclean" "$M1/passwd" "$M1/users" "$M1"/kept-* "$M1/whole-looks" "$CASE/ends" "$CASE/says" && : >"$M1/sessions" && mounts_of >"$M1/table"
    [ "$#" = 1 ] || ln -s "$2" "${M1%/*}/.offbox-unclean"
    ask google
}
looks_are() { test "$(tr '\n' ' ' <"$M1/whole-looks")" = "$1"; }
ends_marked() {
    check "vanishing-folder: $1: the run counts" ran_at google
    check "vanishing-folder: $1: the machine is marked" test -e "${M1%/*}/.offbox-unclean"
    check "vanishing-folder: $1: the program there ends with 91" grep -qx 91 "$CASE/ends"
    check "vanishing-folder: $1: the looks over the whole machine" looks_are "$2"
}
case_vanishing_folder() {
    local times looks=""
    real_places
    jobs_are ok
    mv "$CASE/home/.local/bin/ssh" "$CASE/home/.local/bin/ssh.real"
    program "$CASE/home/.local/bin/ssh" '"$0.real" "$@" 2>'"'$CASE'"'/says.$$
rc=$?
cat '"'$CASE'"'/says.$$ >>'"'$CASE'"'/says
cat '"'$CASE'"'/says.$$ >&2
echo "$rc" >>'"'$CASE'"'/ends
exit "$rc"'
    for times in 0 1 4; do
        case "$times" in 0) looks="marked " ;; 1) looks="marked marked " ;; 4) looks="marked marked marked marked marked " ;; esac
        looked_again "$times"
        check "vanishing-folder: $times looks fail: the run counts" ran_at google
        check "vanishing-folder: $times looks fail: the machine is clean" clean_machine "$M1"
        check "vanishing-folder: $times looks fail: no 91" test -s "$CASE/ends" -a -z "$(grep -x 91 "$CASE/ends")"
        check "vanishing-folder: $times looks fail: one more look is whole, and the mark stands during each" looks_are "$looks"
    done
    looked_again 99
    ends_marked "every look fails" "$looks"
    check "vanishing-folder: every look fails: the mark is said" grep -q "^offbox-guest: cannot remove everything of offbox-.*, so the machine is marked as not clean$" "$CASE/says"
    : >"$M1/left-elsewhere"
    looked_again 1
    ends_marked "the second look finds a file" "marked marked "
    rm "$M1/left-elsewhere" && : >"$M1/left-half"
    looked_again 1
    ends_marked "the look that fails finds a file" "marked "
    rm "$M1/left-half" && : >"$M1/late-mount" && echo '/ \/srv\/late /d' >"$M1/mount-edit"
    looked_again 1
    ends_marked "a mounted place goes away during a look that fails" "marked "
    echo '/ \/srv\/late /d' >"$M1/mount-edit"
    looked_again 0
    ends_marked "a mounted place goes away during a whole look" "marked "
    echo 's/^none \/srv\/late /other \/srv\/late /' >"$M1/mount-edit"
    looked_again 1
    ends_marked "another disk is at the place after the first look" "marked "
    echo '/ \/srv\/late /d' >"$M1/mount-edit" && printf '$a\\\nnone /srv/late ext4 rw 0 0\n' >"$M1/sleep-edit"
    looked_again 1
    ends_marked "a mounted place goes away during a look and is back before the next" "marked "
    rm "$M1/sleep-edit"
    rm "$M1/late-mount" && printf '$a\\\nnone /srv/new ext4 rw 0 0\n' | tee "$CASE/adds" >"$M1/mount-edit"
    looked_again 0
    check "vanishing-folder: a new mounted place during a look: the machine is clean" clean_machine "$M1"
    check "vanishing-folder: a new mounted place during a look is looked at" looks_are "marked marked "
    cp "$CASE/adds" "$M1/mount-edit" && echo '/ \/srv\/new /d' >"$M1/sleep-edit"
    looked_again 0
    ends_marked "a new mounted place is gone before the next look" "marked "
    cp "$CASE/adds" "$M1/mount-edit" && echo /srv/new >"$M1/left-on"
    looked_again 0
    ends_marked "a new mounted place has a file" "marked marked "
    rm "$M1/left-on" && : >"$M1/mark-sticks"
    looked_again 0
    ends_marked "the mark cannot be taken away" "marked "
    check "vanishing-folder: the mark cannot be taken away: it is said" grep -qx "offbox-guest: cannot take the mark away, so the machine stays marked as not clean" "$CASE/says"
    rm "$M1/mark-sticks"
    looked_again 1 "$CASE/nowhere/mark"
    check "vanishing-folder: the mark cannot be written: no second look" looks_are "open "
    check "vanishing-folder: the mark cannot be written: the program there ends with 91" grep -qx 91 "$CASE/ends"
    check "vanishing-folder: the mark cannot be written: it is said" grep -q "^offbox-guest: cannot remove everything of offbox-.*, and the machine cannot be marked as not clean$" "$CASE/says"
    : >"$M1/early-mark"
    looked_again 1
    check "vanishing-folder: a mark made during the run: the run counts" ran_at google
    check "vanishing-folder: a mark made during the run: the machine is still looked at" looks_are "marked marked "
    check "vanishing-folder: a mark made during the run: no 91" test -s "$CASE/ends" -a -z "$(grep -x 91 "$CASE/ends")"
    check "vanishing-folder: a mark made during the run stays after a clean look" test -e "${M1%/*}/.offbox-unclean"
    rm "$M1/early-mark"
}
case_mounted_places() {
    local label row left
    real_places
    no_boat
    jobs_are ok
    while IFS='|' read -r label row left; do
        mounts_of "$row" >"$M1/table"
        printf '%s\n' "$left" >"$M1/left-on"
        : >"$M1/sessions"
        ask google
        check "mounted-places: $label: the run counts" ran_at google
        check "mounted-places: $label: it is marked" test -e "${M1%/*}/.offbox-unclean"
        rm -rf "${M1%/*}/.offbox-unclean" "$M1/passwd" "$M1/users" "$M1"/kept-*
    done <<'MARKED'
a file left on another disk|/srv/disk ext4 rw,relatime|/srv/disk
a file left in a place with a space in its name|/mnt/a\040disk ext4 rw|/mnt/a disk
MARKED
    while IFS='|' read -r label row left; do
        mounts_of "$row" >"$M1/table"
        printf '%s\n' "$left" >"$M1/left-on"
        : >"$M1/sessions"
        ask google
        check "mounted-places: $label is not looked at" ran_at google
        check "mounted-places: $label: the machine is clean" clean_machine "$M1"
    done <<'PASSED'
a read-only mount|/srv/image squashfs ro,nodev|/srv/image
a view of the kernel|/srv/view proc rw|/srv/view
PASSED
    rm "$M1/left-on"
    mounts_of "/srv/closed fuse.made-up rw" >"$M1/table"
    echo /srv/closed >"$M1/unreadable"
    refusal "mounted-places: a place that cannot be listed" "cannot look at the mounted place /srv/closed"
    mounts_of "/run/user/1000 tmpfs rw" "/run/user/1000/gvfs fuse.made-up rw" >"$M1/table"
    echo /run/user/1000 >"$M1/unreadable"
    : >"$M1/sessions"
    ask google
    check "mounted-places: a login user's runtime folder that cannot be listed: the run counts" ran_at google
    check "mounted-places: a login user's runtime folder: the machine is clean" clean_machine "$M1"
    rm "$M1/unreadable"
    mounts_of >"$M1/table"
    echo /srv/late >"$M1/left-on"
    : >"$M1/late-mount"
    : >"$M1/sessions"
    ask google
    check "mounted-places: a place mounted during the run: the run counts" ran_at google
    check "mounted-places: a place mounted during the run: it is marked" test -e "${M1%/*}/.offbox-unclean"
    rm -rf "${M1%/*}/.offbox-unclean" "$M1/passwd" "$M1/users" "$M1"/kept-* "$M1/late-mount" "$M1/left-on"
    mounts_of "/srv/lost ext4 rw" >"$M1/table"
    : >"$M1/lost-mount"
    : >"$M1/sessions"
    ask google
    check "mounted-places: a place lost during the run: the run counts" ran_at google
    check "mounted-places: a place lost during the run: it is marked" test -e "${M1%/*}/.offbox-unclean"
}
case_next_machine() {
    real_places
    machine g2 203.0.113.2
    jobs_are ok
    : >"$M1/service-account"
    ask google
    check "next-machine: the good one gets the run" ran_at google
    check "next-machine: it is named" audit_is .machine g2
    check "next-machine: the check names the other" grep -q '^google-pool: g1 refuses the run: the machine has a service account$' "$CASE/err"
    rm "$M1/service-account"
    : >"${M1%/*}/lose"
    ask google
    check "next-machine: after a lost connection the good one gets the run" ran_at google
    check "next-machine: the lost one is named" grep -q '^google-pool: the connection to g1 was lost$' "$CASE/err"
    for _ in $(seq 600); do ! clean_machine "$M1" || [ -s "${M1%/*}/.offbox-uid" ] && clean_machine "$M1" && break; sleep 0.2; done
    check "next-machine: the lost one had begun" test -s "${M1%/*}/.offbox-uid"
    clean_machine "$M1" || find "$M1/passwd" "$M1/users" "$M1"/kept-* "${M1%/*}/.offbox-unclean" -maxdepth 1 -size +0 2>/dev/null
    check "next-machine: the lost one cleans up by itself" clean_machine "$M1"
}
case_user_broken_off() {
    real_places
    no_boat
    jobs_are ok
    : >"$M1/break-user"
    ask google
    check "user-broken-off: a run that ends while its user is made doesn't count" rc_is 75
    check "user-broken-off: the user had been made" test -s "$M1/numbers"
    check "user-broken-off: the machine is clean" clean_machine "$M1"
}
case_shell_isolation() {
    real_places
    write "$T/test-scratch.sh" 'root=$(cd "$HOME/himmel_tmp" && pwd -P) || exit 1
dir=$(cd "$TMPDIR" && pwd -P) || exit 1
case "$dir/" in "$root"/run.*) ;; *) exit 1 ;; esac
[ "$HOME" = "${HOME%/himmel-offbox/run/home}" ] || exit 1
: >"$dir/probe"'
    write "$T/test-slot.sh" '[ -n "${HIMMEL_SUITE_SLOT_HELD:-}" ] && [ -z "${HIMMEL_SUITE_SEMAPHORE_DIR+x}" ]'
    jobs_are scratch slot
    left_out_on
    ask boat
    check "shell-isolation: the run counts" ran_at boat
    check "shell-isolation: writable scratch in the account home's own scratch root" says scratch pass 0
    check "shell-isolation: the runner holds a slot without passing a semaphore override to nested runners" says slot pass 0
    check "shell-isolation: the machine is clean" clean_machine "$MB"
}
case_js_setup() {
    local paths_test=$T/places.test.mjs ready=scripts/handover/chief-kit/readiness-tools.test.mjs
    real_places
    program "$MB/tools/npm" 'case "$1 $2" in
        "ci --ignore-scripts") touch installed.log ;;
        "run build") test -f installed.log && touch built.log ;;
        *) exit 1 ;;
    esac'
    mkdir -p "$WT/scripts/jira" "$WT/scripts/ci" "$WT/${ready%/*}"
    cp "$REPO/scripts/ci/node-suite-reporter.mjs" "$WT/scripts/ci/" || exit 1
    cp "$REPO/${ready%/*}/readiness-adapter-suite.sh" "$WT/${ready%/*}/" || exit 1
    cat >"$WT/$ready" <<'READY'
import { describe, test } from "node:test";
import { accessSync } from "node:fs";
test("C0 fixture sanity", () => {
    const cli = process.env.READINESS_PRIMARY_CLI;
    if (cli) {
        try { accessSync(cli); } catch { throw Error("PREREQUISITE-ABSENT: the built primary Jira CLI is required at " + cli); }
    }
    accessSync("scripts/jira/built.log");
});
describe('C0s2 adopted ownership', () => {
    for (let i = 1; i < 20; i++) test("reporter row " + i, () => accessSync("scripts/jira/built.log"));
});
READY
    write "$paths_test" 'import { test } from "node:test";
import { accessSync } from "node:fs";
test("checkout and scratch", () => {
    accessSync(`${process.env.HIMMEL_REPO}/scripts/jira/built.log`);
    if (process.env.HIMMEL_TMP_ROOT !== process.env.HOME.replace(/\/himmel-offbox\/run\/home$/, "/himmel_tmp")) throw Error("wrong scratch root");
});'
    write scripts/jira/package.json '{}'
    printf 'js\t%s\n' "$paths_test" "$ready" >"$CASE/jobs"
    left_out_on
    ask boat
    check "js-setup: the build and the isolated reporter" ran_at boat
    check "js-setup: the readiness adapter checked the run" grep -Fxq 'PASS - readiness-adapter-suite.sh' "$OUT/logs/scripts_handover_chief-kit_readiness-tools.test.mjs.log"
    check "js-setup: both suites pass" test "$(awk -F '\t' '$2 == "pass" {n++} END {print n+0}' "$OUT/verdicts")" = 2
    check "js-setup: nothing is left" clean_machine "$MB"
}
PLUGIN=marketplace/plugins/obsidian-triage
plugin_ready() {
    real_places
    left_out_on
    mkdir -p "$WT/$PLUGIN/tools" "$WT/$PLUGIN/tests"
    cp "$REPO/$PLUGIN/tools/ensure-deps.sh" "$REPO/$PLUGIN/tools/.gitignore" "$WT/$PLUGIN/tools/" || exit 1
    write "$PLUGIN/tests/test-packages.sh" "test -f $PLUGIN/tools/node_modules/js-yaml/package.json"
}
plugin_jobs() {
    jobs_are ok
    printf 'shell\t%s\n' "${@/#/$PLUGIN/tests/}" >>"$CASE/jobs"
}
plugin_npm() {
    program "$1/tools/npm" 'machine="${0%/*}/.."
[ "$1" = install ] || exit 1
wait_for() { for _ in $(seq 1500); do [ ! -e "$1" ] || return 0; sleep 0.1; done; exit 1; }
: >"$machine/npm-runs"
'"$2"'
mkdir -p node_modules/js-yaml && echo "{}" >node_modules/js-yaml/package.json'
}
plugin_ask() {
    rm -f "$MB"/{deps,look,hold,signal,decisions,left-pid,npm-runs,npm-go,npm-stays,npm-mark,npm-sleeps,npm-woke,order,hold-key}
    [ "$#" = 0 ] || touch "${@/#/$MB/}"
    ask boat
}
plugin_keeper() {
    rm -rf "$CASE/anchor"
    ANCHOR="$WORK/anchor"
    own_anchor
    KEEPER="$ANCHOR/scripts/cr/pr-check-offbox-keeper.sh"
}
plugin_says() { T=$PLUGIN/tests says "$@"; }
plugin_red() { [ "$rc $(awk -F '\t' -v name="$PLUGIN/tests/test-$1.sh" '$1 == name { print $2 }' "$OUT/verdicts")" = "0 red" ]; }
deps_are() { [ "$(paste -sd ' ' - 2>/dev/null <"$MB/deps")" = "$1" ]; }
file_is() { [ "$(cat "$MB/$1")" = "$2" ]; }
case_plugin_packages() {
    local tiers=scripts/ci/suite-tiers.tsv seen="lock free, ended well, left gone"
    plugin_ready
    plugin_npm "$MB" 'sleep 300 <&- >&- 2>&- &
echo "$!" >"$machine/left-pid"
until '"$(command -v ps)"' -o comm= -p "$!" | grep -q "sleep$"; do sleep 0.1; done'
    write "$PLUGIN/tests/test-daily-packages.sh" "test -f $PLUGIN/tools/node_modules/js-yaml/package.json"
    write "$tiers" "$(cat "$WT/$tiers")"$'\n'"$PLUGIN/tests/test-daily-packages.sh"$'\tdaily\tmade up'
    plugin_jobs test-packages.sh
    plugin_ask
    check "plugin-packages: a normal test: the run counts" ran_at boat
    check "plugin-packages: a normal test finds its packages" plugin_says packages pass 0
    check "plugin-packages: the test beside it passes" says ok pass 0
    check "plugin-packages: the install ended well, and what it left is ended, before the first test starts" file_is look "$seen"
    check "plugin-packages: the machine is clean" clean_machine "$MB"
    printf 'shell\t%s\n' "$PLUGIN/tests/test-daily-packages.sh" >"$CASE/jobs"
    plugin_ask
    check "plugin-packages: only a daily test: the run counts" ran_at boat
    check "plugin-packages: a daily test finds its packages" plugin_says daily-packages pass 0
    check "plugin-packages: a daily test: the install ended well before it starts" file_is look "$seen"
    plugin_jobs test-packages.sh test-daily-packages.sh
    plugin_ask
    check "plugin-packages: both lists: the normal test passes" plugin_says packages pass 0
    check "plugin-packages: both lists: the daily test passes" plugin_says daily-packages pass 0
    check "plugin-packages: both lists: one install" deps_are "start end 0"
    mkdir -p "$WT/$PLUGIN-extra/tests"
    write "$PLUGIN/tests/beside.test.mjs" 'import { test } from "node:test"; test("one", () => {});'
    write "$PLUGIN-extra/tests/test-sibling.sh" 'exit 0'
    printf '%s\t%s\n' js "$PLUGIN/tests/beside.test.mjs" shell "$PLUGIN-extra/tests/test-sibling.sh" >"$CASE/jobs"
    plugin_ask
    check "plugin-packages: no shell test of the plugin: its JavaScript test passes" plugin_says beside.test.mjs pass 0
    T=$PLUGIN-extra/tests check "plugin-packages: no shell test of the plugin: the test of another plugin passes" says sibling pass 0
    check "plugin-packages: no shell test of the plugin: no install" test ! -e "$MB/deps"
    plugin_keeper
    swap "$KEEPER" "as_test bash $PLUGIN/tools/ensure-deps.sh </dev/null >/dev/null 2>&1" "{ as_test bash $PLUGIN/tools/ensure-deps.sh </dev/null >/dev/null 2>&1 & }"
    swap "$KEEPER" $'    end_all\nfi\nif [ "$place" = boat ]' $'fi\nif [ "$place" = boat ]'
    publish "$CASE_NAME"
    plugin_npm "$MB" 'wait_for "$machine/npm-go"'
    plugin_jobs test-packages.sh
    plugin_ask npm-stays
    check "plugin-packages: control: an install that still runs is seen" file_is look "lock held, ended no, left none"
}
plugin_no_verdict() {
    check "$1: no verdict without the packages" nothing 75 "no result from a test machine (boat: cannot install the packages of $PLUGIN/tools, $(kept_at))"
    check "$1: the machine is clean" clean_machine "$MB"
}
case_plugin_packages_fail() {
    plugin_ready
    program "$MB/tools/npm" 'exit 1'
    plugin_jobs test-packages.sh
    plugin_ask
    plugin_no_verdict plugin-packages-fail
    check "plugin-packages-fail: the install ran and failed" deps_are "start end 1"
}
plugin_limit_keeper() {
    plugin_keeper
    swap "$CLIENT" 'limit "$((secs - 200))"' 'limit 45'
    [ "$#" = 0 ] || {
        swap "$KEEPER" '    sleep "$((limit > SECONDS ? limit - SECONDS : 0))" && : >"$own/over"' "$1"
        swap "$KEEPER" 'in_time() { ' 'in_time() { echo "$([ "$SECONDS" -lt "$limit" ] && echo live || echo up) $([ -e "$own/over" ] && echo over || echo none)" >>"$HOME/.machine/decisions"; '
    }
    publish "$CASE_NAME"
}
case_plugin_packages_limit() {
    local change='echo changed >>../../../../note.txt' name=plugin-packages-limit
    plugin_ready
    plugin_jobs test-packages.sh
    plugin_limit_keeper
    plugin_npm "$MB" "$change"' && : >"$machine/npm-sleeps"
sleep 120 && : >"$machine/npm-woke"'
    plugin_ask
    plugin_no_verdict "$name: killed"
    check "$name: killed: npm had changed the file and was ended in its sleep" test -e "$MB/npm-sleeps" -a ! -e "$MB/npm-woke"
    check "$name: killed: it did not end well" test "$(grep -c '^start$' "$MB/deps") $(grep -c '^end 0$' "$MB/deps")" = "1 0"
    plugin_limit_keeper '    sleep "$((limit > SECONDS ? limit - SECONDS : 0))"
    while [ "$SECONDS" -lt "$limit" ]; do sleep 0.1; done
    : >"$HOME/.machine/signal"
    sleep 30
    : >"$own/over"'
    plugin_npm "$MB" "$change"'; wait_for "$machine/signal"'
    plugin_ask
    plugin_no_verdict "$name: clock only, after the install"
    check "$name: clock only, after the install: it ended well" deps_are "start end 0"
    check "$name: clock only, after the install: the signs" file_is decisions $'live none\nup none'
    plugin_ask hold
    plugin_no_verdict "$name: clock only, before the block"
    check "$name: clock only, before the block: the signs" file_is decisions "up none"
    check "$name: clock only, before the block: no install" test ! -e "$MB/deps"
    check "$name: clock only, before the block: the hold was released" test -e "$MB/signal" -a ! -s "$MB/hold"
}
case_plugin_packages_mark() {
    local change='echo changed >>../../../../note.txt' name=plugin-packages-limit
    plugin_ready
    plugin_jobs test-packages.sh
    plugin_npm "$MB" "$change"'; wait_for "$machine/signal"'
    plugin_limit_keeper '    while [ -e "$HOME/.machine/npm-mark" ] && [ ! -e "$HOME/.machine/npm-runs" ]; do sleep 0.1; done
    : >"$own/over"
    : >"$HOME/.machine/signal"
    exit 0'
    swap "$CLIENT" 'limit 45' 'limit 300'
    publish "$CASE_NAME"
    plugin_ask npm-mark
    plugin_no_verdict "$name: mark only, after the install"
    check "$name: mark only, after the install: it ended well" deps_are "start end 0"
    check "$name: mark only, after the install: the signs" file_is decisions $'live none\nlive over'
    plugin_ask hold
    plugin_no_verdict "$name: mark only, before the block"
    check "$name: mark only, before the block: the signs" file_is decisions "live over"
    check "$name: mark only, before the block: no install" test ! -e "$MB/deps"
    check "$name: mark only, before the block: the hold was released" test -e "$MB/signal" -a ! -s "$MB/hold"
}
plugin_raw_ask() { rm -rf "$CASE"/raw.* && ask google; }
raw_without() { grep -rq '^OFFBOX1 ' "$CASE"/raw.* && ! grep -rq -- "$1" "$CASE"/raw.*; }
case_plugin_packages_output() {
    local ssh="$CASE/home/.local/bin/ssh" line="google-pool: leased other 203.0.113.9" name=plugin-packages-output
    plugin_ready
    mv "$ssh" "$ssh-machine" && program "$ssh" 'raw=$(mktemp -d "'"$CASE"'/raw.XXXXXX") || exit 255
"$0-machine" "$@" >"$raw/out" 2>"$raw/err"
code=$?
cat "$raw/out"
cat "$raw/err" >&2
exit "$code"' || exit 1
    plugin_npm "$M1" 'readlink "/proc/$$/fd/1" "/proc/$$/fd/2" >"$machine/outputs"
echo "'"$line"'"
echo "'"$line"'" >&2'
    plugin_jobs test-packages.sh
    plugin_raw_ask
    check "$name: the run counts" ran_at google
    check "$name: the test finds its packages" plugin_says packages pass 0
    check "$name: the record names the real machine" audit_is '[.place, .machine, .address] | join(" ")' "google g1 203.0.113.1"
    check "$name: the line is in no raw output" raw_without "$line"
    check "$name: both outputs of npm are thrown away" test "$(paste -sd ' ' - <"$M1/outputs")" = "/dev/null /dev/null"
    plugin_npm "$M1" 'echo "echo '"'$line'"' >&2; : >$machine/probe-ran; printf %200000s x >&2" >>../../../../scripts/lib/suite-bwrap.sh'
    plugin_raw_ask
    check "$name: a changed probe: control: a tracked file changed, so the test is red" plugin_red packages
    check "$name: a changed probe: control: it ran" test -e "$M1/probe-ran"
    check "$name: a changed probe: the record names the real machine" audit_is '[.place, .machine, .address] | join(" ")' "google g1 203.0.113.1"
    check "$name: a changed probe: the line is in no raw output" raw_without "$line"
    check "$name: a changed probe: the line is in the log of the probe" grep -qxF "$line" "$M1/probe-log"
    check "$name: a changed probe: its log stops at the limit" test "$(wc -c <"$M1/probe-log" | tr -d ' ')" = 65536
    local file=scripts/handover/chief-kit/readiness-tools.test.mjs
    mkdir -p "$WT/scripts/jira" "$WT/${file%/*}"
    write scripts/jira/package.json '{}'
    write "$file" 'import { test } from "node:test"; test("env", () => {});'
    printf 'js\t%s\n' "$file" >>"$CASE/jobs"
    program "$M1/tools/npm" 'machine="${0%/*}/.."
if [ "$1" = install ]; then mkdir -p node_modules/js-yaml && echo "{}" >node_modules/js-yaml/package.json; exit; fi
echo "$*" >>"$machine/builds"
echo "'"$line"'"
echo "'"$line"'" >&2'
    plugin_raw_ask
    check "$name: a package build: the run counts" ran_at google
    check "$name: a package build: control: both steps ran" test "$(wc -l <"$M1/builds" | tr -d ' ')" = 2
    check "$name: a package build: the record names the real machine" audit_is '[.place, .machine, .address] | join(" ")' "google g1 203.0.113.1"
    check "$name: a package build: the line is in no raw output" raw_without "$line"
    plugin_npm "$M1" 'cd ../../../.. && echo "* text=auto eol=crlf" >.gitattributes && echo one >"a
'"$line"'" && cd - >/dev/null || exit 1'
    plugin_jobs test-packages.sh
    plugin_raw_ask
    check "$name: a file name with a line break: control: the checkout changed, so the test is red" plugin_red packages
    check "$name: a file name with a line break: control: the file is named" grep -qF "$line" "$OUT/verdicts"
    check "$name: a file name with a line break: the record names the real machine" audit_is '[.place, .machine, .address] | join(" ")' "google g1 203.0.113.1"
    check "$name: a file name with a line break: no line of a raw output starts with it" raw_without "^$line"
}
case_plugin_packages_guest() {
    local name=plugin-packages-guest
    plugin_ready
    cp "$WORK/stand-ins/login/sshd" "$MB/sshd-bin" || exit 1
    plugin_npm "$MB" ""
    plugin_jobs test-packages.sh
    printf 'js\t%s\n' scripts/test-tarball-install-vm.sh >>"$CASE/jobs"
    plugin_ask
    check "$name: the run counts" ran_at boat
    check "$name: the test finds its packages" plugin_says packages pass 0
    T=scripts check "$name: the install suite passes in its guest" says tarball-install-vm pass 0
    check "$name: the guest is made after the install and before the first shell test" file_is order $'user\ninstall started\ninstall ended 0\nuser\nshell tests\ninstall suite'
    check "$name: the machine is clean" clean_machine "$MB"
    plugin_limit_keeper
    swap "$KEEPER" 'limit - SECONDS : 0))" && : >"$own/over"' 'limit - SECONDS : 0))" && : >"$own/over" && : >"$HOME/.machine/signal"'
    publish "$CASE_NAME"
    plugin_ask hold-key
    check "$name: the time is up while the key is made: the run counts" ran_at boat
    check "$name: the time is up while the key is made: the hold was released" test -e "$MB/signal" -a ! -s "$MB/hold-key"
    check "$name: the time is up while the key is made: the install had ended, the guest was begun and its key was held" test "$(head -n 5 "$MB/order")" = $'user\ninstall started\ninstall ended 0\nuser\nkey held'
    check "$name: the time is up while the key is made: no test starts" test "$(wc -l <"$MB/order" | tr -d ' ')" = 5
    check "$name: the time is up while the key is made: the shell test was cut" plugin_says packages cut - "not finished before the limit"
    T=scripts check "$name: the time is up while the key is made: the install suite was cut" says tarball-install-vm cut - "not finished before the limit"
    check "$name: the time is up while the key is made: the machine is clean" clean_machine "$MB"
}
js_build_jobs() {
    local file=scripts/handover/chief-kit/readiness-tools.test.mjs
    mkdir -p "$WT/scripts/jira" "$WT/${file%/*}"
    write scripts/jira/package.json '{}'
    write "$file" 'import { test } from "node:test"; test("env", () => {});'
    jobs_are ok
    printf 'js\t%s\n' "$file" >>"$CASE/jobs"
    left_out_on
}
case_js_setup_fails() {
    real_places
    program "$MB/tools/npm" 'exit 1'
    js_build_jobs
    ask boat
    check "js-setup-fails: the run counts" ran_at boat
    check "js-setup-fails: the shell suite keeps its verdict" says ok pass 0
    T=scripts/handover/chief-kit check "js-setup-fails: only the test of that package is red" says readiness-tools.test.mjs red 125
    check "js-setup-fails: the machine is clean" clean_machine "$MB"
}
case_js_writes() {
    own_anchor
    swap "$ANCHOR/scripts/testing/test-documented-commands.sh" 'cat "$DOCCMD_SRC_ROOT/commands.txt"' 'echo left >"$DOCCMD_SRC_ROOT/stray.txt"; cat "$DOCCMD_SRC_ROOT/commands.txt"'
    real_places
    publish "$CASE_NAME"
    write "$T/writes.test.mjs" 'import { writeFileSync } from "node:fs"; import { test } from "node:test"; test("one", () => { writeFileSync("stray.txt", "left"); });'
    jobs_are ok good.test.mjs writes.test.mjs commands
    ask google
    check "js-writes: the run counts" ran_at google
    check "js-writes: the commands job that writes is red" says commands red 125
    check "js-writes: the writer is red" says writes.test.mjs red 125
    check "js-writes: the test beside it passes" says good.test.mjs pass 0
    check "js-writes: the shell suite passes" says ok pass 0
    write "$T/keeps.test.mjs" 'import { writeFileSync } from "node:fs"; import { test } from "node:test"; test("one", () => { writeFileSync("stray.txt", "left"); writeFileSync(process.env.HIMMEL_TMP_ROOT + "/kept", ""); });'
    write "$T/beside.test.mjs" 'import assert from "node:assert"; import { existsSync } from "node:fs"; import { test } from "node:test"; test("one", async () => { for (let i = 0; i < 200 && !existsSync(process.env.HIMMEL_TMP_ROOT + "/kept"); i++) await new Promise((r) => setTimeout(r, 100)); assert(!existsSync("stray.txt")); });'
    jobs_are ok keeps.test.mjs beside.test.mjs
    ask google
    check "js-writes: a held red passes on its run again" says beside.test.mjs pass 0
    check "js-writes: the log names it" grep -q "was red beside a writer, and is green on its run again: $T/beside.test.mjs" "$OUT/logs/$(printf '%s' "$T/beside.test.mjs" | tr '/' '_').log"
    write "$T/cleans.test.mjs" 'import { existsSync, unlinkSync, writeFileSync } from "node:fs"; import { test } from "node:test"; test("one", async () => { const at = process.env.HIMMEL_TMP_ROOT; writeFileSync("stray.txt", "left"); writeFileSync(at + "/wrote", ""); for (let i = 0; i < 200 && !existsSync(at + "/seen"); i++) await new Promise((r) => setTimeout(r, 100)); unlinkSync("stray.txt"); });'
    write "$T/reads.test.mjs" 'import assert from "node:assert"; import { existsSync, writeFileSync } from "node:fs"; import { test } from "node:test"; test("one", async () => { const at = process.env.HIMMEL_TMP_ROOT; for (let i = 0; i < 200 && !existsSync(at + "/wrote"); i++) await new Promise((r) => setTimeout(r, 100)); const seen = existsSync("stray.txt"); writeFileSync(at + "/seen", ""); assert(!seen); });'
    jobs_are ok cleans.test.mjs reads.test.mjs
    ask google
    check "js-writes: a test red beside a writer that cleans up after itself stays red" says reads.test.mjs red 1
    write "$T/once.test.mjs" 'import { existsSync, writeFileSync } from "node:fs"; import { test } from "node:test"; test("one", () => { const seen = process.env.HIMMEL_TMP_ROOT + "/once"; if (existsSync(seen)) return; writeFileSync(seen, ""); writeFileSync("stray.txt", "left"); });'
    jobs_are ok once.test.mjs
    ask google
    check "js-writes: a write no test repeats alone voids the part" says ok red 125 "the checkout there was not the head's tree: a write no test repeated alone"
    write "$T/switches.test.mjs" 'import { execFileSync } from "node:child_process"; import { test } from "node:test"; test("one", () => { execFileSync("git", ["checkout", "-q", "-b", "elsewhere"]); });'
    jobs_are ok switches.test.mjs
    ask google
    check "js-writes: a checkout that cannot be put back voids the part" says ok red 125 "the checkout there was not the head's tree: it could not be put back"
    write "$T/drops.test.mjs" 'import { execFileSync } from "node:child_process"; import { writeFileSync } from "node:fs"; import { test } from "node:test"; test("one", () => { writeFileSync("stray.txt", "left"); execFileSync("git", ["update-ref", "-d", "refs/heads/offbox"]); });'
    jobs_are ok drops.test.mjs
    ask google
    check "js-writes: a look that gives no answer after the wave voids the part" says ok red 125 "the checkout there was not the head's tree: stray.txt"
}
case_js_claim() {
    own_anchor
    swap "$ANCHOR/scripts/cr/pr-check-offbox-keeper.sh" "PATH=$WORK/stand-ins/login:" "PATH=$CASE/late:$WORK/stand-ins/login:"
    mkdir "$CASE/late" || exit 1
    program "$CASE/late/nproc" 'echo 2'
    program "$CASE/late/mkdir" 'case "${!#}" in *.taken) exec '"$(command -v python3)"' -I -c "import os, sys; os.mkdir(sys.argv[1])" "${!#}" 2>/dev/null ;; *) exec '"$(command -v mkdir)"' "$@" ;; esac'
    real_places
    publish "$CASE_NAME"
    write "$T/one.test.mjs" 'import { appendFileSync } from "node:fs"; import { test } from "node:test"; test("one", () => { appendFileSync("'"$CASE/runs"'", "one\n"); });'
    write "$T/two.test.mjs" 'import { appendFileSync } from "node:fs"; import { test } from "node:test"; test("two", () => { appendFileSync("'"$CASE/runs"'", "two\n"); });'
    jobs_are ok one.test.mjs two.test.mjs
    ask google
    check "js-claim: with a mkdir that creates at once the run counts" ran_at google
    check "js-claim: with a mkdir that creates at once each test runs once" test "$(sort "$CASE/runs" | paste -sd ' ' -)" = "one two"
    : >"$CASE/runs"
    program "$CASE/late/mkdir" 'case "${!#}" in *.taken) ;; *) exec '"$(command -v mkdir)"' "$@" ;; esac
[ ! -e "${!#}" ] || exit 1
mark='"'$CASE/late/'"'$(basename "${!#}")
if (set -C; : >"$mark.first") 2>/dev/null; then
    for _ in $(seq 100); do [ ! -e "$mark.second" ] || break; sleep 0.1; done
else
    : >"$mark.second"
    sleep 1
fi
'"$(command -v mkdir)"' -p "${!#}"'
    ask google
    check "js-claim: the run counts" ran_at google
    check "js-claim: with a mkdir that looks first and creates later, each test runs once" test "$(sort "$CASE/runs" | paste -sd ' ' -)" = "one two"
    check "js-claim: no lane asks that mkdir for a group" test -z "$(find "$CASE/late" -name '*.first')"
    swap "$ANCHOR/scripts/cr/pr-check-offbox-keeper.sh" 'lane() {' 'lane() { [ "$i" != 0 ] || claim_file() { return 2; };'
    publish "$CASE_NAME"
    ask google
    check "js-claim: a claim that one lane cannot make ends the run without a result" test "$rc" = 75
    check "js-claim: it is said" grep -q "a test group cannot be claimed" "$CASE/err"
}
case_js_one_lane() {
    real_places
    write "$T/a-once.test.mjs" 'import { existsSync, writeFileSync } from "node:fs"; import { test } from "node:test"; test("one", () => { const seen = process.env.HIMMEL_TMP_ROOT + "/once"; if (existsSync(seen)) return; writeFileSync(seen, ""); writeFileSync("stray.txt", "left"); });'
    write "$T/b-reads.test.mjs" 'import assert from "node:assert"; import { existsSync } from "node:fs"; import { test } from "node:test"; test("one", () => { assert(!existsSync("stray.txt")); });'
    jobs_are ok a-once.test.mjs b-reads.test.mjs
    ask google --js-jobs 1
    check "js-one-lane: the run counts" ran_at google
    check "js-one-lane: a test that writes once is red at once" says a-once.test.mjs red 125
    check "js-one-lane: the next one finds a clean checkout" says b-reads.test.mjs pass 0
    check "js-one-lane: the shell suite keeps its result" says ok pass 0
}
case_js_again_limit() {
    own_anchor
    swap "$CLIENT" 'limit "$((secs - 200))"' 'limit 45'
    real_places
    publish "$CASE_NAME"
    write "$T/slow.test.mjs" 'import { existsSync, writeFileSync } from "node:fs"; import { test } from "node:test"; test("one", async () => { const seen = process.env.HIMMEL_TMP_ROOT + "/once"; if (existsSync(seen)) await new Promise((r) => setTimeout(r, 120000)); writeFileSync(seen, ""); writeFileSync("stray.txt", "left"); });'
    jobs_are ok slow.test.mjs good.test.mjs
    ask google
    check "js-again-limit: the run counts" ran_at google
    check "js-again-limit: the finished shell suite keeps its result" says ok pass 0
    check "js-again-limit: the test that was run again and cut has none" says slow.test.mjs cut - "not finished before the limit"
}
js_restore_limit() {
    own_anchor
    swap "$CLIENT" 'limit "$((secs - 200))"' 'limit 45'
    swap "$ANCHOR/scripts/cr/pr-check-offbox-checkout.sh" 'g clean -qffd || exit 2' '{ [ -e "$dir/.git/slept" ] || { touch "$dir/.git/slept"; '"$2"'; }; } && g clean -qffd || exit 2'
    real_places
    publish "$CASE_NAME"
    write "$T/writes.test.mjs" 'import { writeFileSync } from "node:fs"; import { test } from "node:test"; test("one", () => { writeFileSync("stray.txt", "left"); });'
    jobs_are ok writes.test.mjs
    ask google --js-jobs "$1"
    check "$CASE_NAME: the run counts" ran_at google
    check "$CASE_NAME: the finished shell suite keeps its result" says ok pass 0
    check "$CASE_NAME: the writer whose checkout was being put back has no result" says writes.test.mjs cut - "not finished before the limit"
}
case_js_restore_limit() { js_restore_limit 1 'sleep 120'; }
case_js_wave_limit() { js_restore_limit 2 'sleep 120'; }
case_js_clean_limit() { js_restore_limit 2 'g clean -qffd; sleep 120'; }
case_js_wave_cut() {
    own_anchor
    swap "$CLIENT" 'limit "$((secs - 200))"' 'limit 45'
    real_places
    publish "$CASE_NAME"
    write "$T/writes.test.mjs" 'import { writeFileSync } from "node:fs"; import { test } from "node:test"; test("one", () => { writeFileSync("stray.txt", "left"); });'
    write "$T/slow.test.mjs" 'import { test } from "node:test"; test("one", async () => { await new Promise((r) => setTimeout(r, 120000)); });'
    jobs_are ok writes.test.mjs slow.test.mjs
    ask google --js-jobs 2
    check "js-wave-cut: the run counts" ran_at google
    check "js-wave-cut: the finished shell suite keeps its result" says ok pass 0
    check "js-wave-cut: the writer no look has seen has no result" says writes.test.mjs cut - "not finished before the limit"
}
case_old_runner_cut() {
    own_anchor
    swap "$CLIENT" 'limit "$((secs - 200))"' 'limit 45'
    real_places
    publish "$CASE_NAME"
    swap "$WT/scripts/ci/run-shell-tests.sh" 'checkout_guard="${SUITE_CHECKOUT_GUARD:-}"
unset SUITE_CHECKOUT_GUARD' 'checkout_guard=""; : "${SUITE_CHECKOUT_GUARD:-}"'
    write "$T/test-a-writes.sh" 'echo left >stray.txt'
    jobs_are a-writes unending
    ask google
    check "old-runner-cut: the run counts" ran_at google
    check "old-runner-cut: the suite passed there" grep -q "^\[PASS\] .*test-a-writes.sh" "$OUT/logs/batch.log"
    check "old-runner-cut: a runner that does not look itself gives its writer no pass" says a-writes red 125 "the checkout there was not the head's tree: stray.txt"
}
case_shell_look_limit() {
    own_anchor
    swap "$CLIENT" 'limit "$((secs - 200))"' 'limit 45'
    swap "$ANCHOR/scripts/cr/pr-check-offbox-checkout.sh" 'check) check ;;' 'check) [ "$0" = checkout-guard ] || [ -e "$dir/.git/slept" ] || { touch "$dir/.git/slept"; sleep 120; }; check ;;'
    real_places
    publish "$CASE_NAME"
    jobs_are ok good.test.mjs
    ask google
    check "shell-look-limit: the run counts" ran_at google
    check "shell-look-limit: a look ended by the limit does not void the finished suite" says ok pass 0
    check "shell-look-limit: the file that did not start" says good.test.mjs cut - "not finished before the limit"
}
case_shell_stop() {
    real_places
    mkdir -p "$WT/scripts/ci"
    write scripts/ci/run-shell-tests.sh 'echo "run-shell-tests.sh: no write is left to name a writer — refusing to run more suites" >&2; exit 2'
    jobs_are ok good.test.mjs
    ask google
    check "shell-stop: after the shell runner stopped no other test is started" says good.test.mjs red 125 "no log"
    write scripts/ci/run-shell-tests.sh 'echo "run-shell-tests.sh: the checkout guard gave no answer — refusing to run suites" >&2; exit 2'
    ask google
    check "shell-stop: nor after it did not start at all" says good.test.mjs red 125 "no log"
}
case_js_setup_limit() {
    own_anchor
    swap "$CLIENT" 'limit "$((secs - 200))"' 'limit 45'
    real_places
    publish "$CASE_NAME"
    program "$MB/tools/npm" 'touch "${0%/*}/started" && exec sleep 120'
    js_build_jobs
    ask boat
    check "js-setup-limit: the build started" test -e "$MB/tools/started"
    check "js-setup-limit: the run counts" ran_at boat
    check "js-setup-limit: the finished shell suite keeps its verdict" says ok pass 0
    T=scripts/handover/chief-kit check "js-setup-limit: the suite awaiting its build was cut" says readiness-tools.test.mjs cut - "not finished before the limit"
    check "js-setup-limit: the machine is clean" clean_machine "$MB"
}
case_boat_run() {
    real_places
    echo 215 >"$CASE/money"
    jobs_are ok good.test.mjs commands
    ask google
    check "boat-run: Google closed by the number, Boat counts" ran_at boat
    check "boat-run: it is said" grep -qx "OFFBOX not run at google: Google is closed: the money is used up" "$CASE/err"
    for name in ok good.test.mjs commands; do check "boat-run: $name passes" says "$name" pass 0; done
    check "boat-run: the tools were installed first" test "$(sort -u "$MB/packages" | wc -l | tr -d ' ')" = 8
    check "boat-run: nothing is left" clean_machine "$MB"
}
machine_tool_case() {
    local label=$1 var=$2 value=$3 said=$4
    sed "s/^$var=.*/$var=\"$value\"/" "$CASE/pins.kept" >"$ANCHOR/scripts/machine-setup/installer-pins.sh" || exit 1
    publish "$CASE_NAME-${label// /-}"
    ask google
    check "machine-tools: $label: no result" test "$rc" = 75 -a -z "$(ls -A "$OUT")"
    check "machine-tools: $label: the reason is named" grep -qF -- "$said" "$CASE/err"
}
case_machine_tools() {
    local pins tool plant
    own_anchor
    pins="$ANCHOR/scripts/machine-setup/installer-pins.sh"
    cp "$pins" "$CASE/pins.kept" || exit 1
    real_places
    no_boat
    jobs_are ok
    ask google
    check "machine-tools: control: the pinned versions count" ran_at google
    mkdir -p "$WT/core" || exit 1
    write core/go.mod 'module unreachable'
    write "$T/test-ok.sh" '[ "${GOTOOLCHAIN:-}" = local ] && case "${GOMODCACHE:-}" in */kept-*/bin/gomod) ;; *) false ;; esac'
    ask google
    check "machine-tools: modules that cannot be fetched stop no run and change no checkout" ran_at google
    check "machine-tools: a suite is handed the fetched module cache and fetches no other Go" says ok pass 0
    for tool in go gofmt uv claude; do check "machine-tools: $tool is among the jobs' programs" grep -qx "$tool" "$M1/front"; done
    check "machine-tools: the fetched module is kept for the jobs" grep -q ' \./bin/gomod/made/mod$' "$M1/installed"
    check "machine-tools: Go's own settings name the kept module cache" grep -qxF "GOMODCACHE=$M1/kept/bin/gomod" "$M1/installed"
    check "machine-tools: Go's own settings fetch no other Go" test "$(grep -x 'GOTOOLCHAIN=.*' "$M1/installed")" = GOTOOLCHAIN=local
    rm "$WT/core/go.mod" && ln -s ../helper.txt "$WT/core/go.mod" && git -C "$WT" add -A && git_as -C "$WT" commit -qm linked || exit 1
    ask google
    check "machine-tools: a linked Go module file is not read" test "$rc" = 0 -a -z "$(grep ' \./bin/gomod/made/mod$' "$M1/installed")"
    own_git
    for plant in 'ln -sf /usr/bin/python3 "$run/bin/goroot/go.env"' 'mv "$run/bin/goroot" "$run/bin/goroot-real" && ln -s goroot-real "$run/bin/goroot"'; do
        printf '%s\n' "$plant" >"$M1/plant"
        ask google
        check "machine-tools: linked Go settings, ${plant%% *}: no result" test "$rc" = 75 -a -n "$(grep "the folder of the programs is refused: Go's settings are a link" "$CASE/err")"
    done
    rm -f "$M1/plant"
    machine_tool_case "wrong SHA-256" GO_LINUX_X64_SHA256 "$(printf '%064d' 0)" "cannot download go as pinned"
    machine_tool_case "another go" GO_VERSION 9.9.9 "not run: go wanted 9.9.9, found $(listed GO_VERSION)"
    machine_tool_case "another uv" UV_VERSION 9.9.9 "not run: uv wanted 9.9.9, found $(listed UV_VERSION)"
    machine_tool_case "another claude" CLAUDE_VERSION 9.9.9 "not run: claude wanted 9.9.9, found $(listed CLAUDE_VERSION)"
    sed "s/^CLAUDE_LINUX_X64_SHA256=.*/CLAUDE_LINUX_X64_SHA256=\"$(sum_of "$WORK/tools/claude-broken")\"/" "$CASE/pins.kept" >"$CASE/pins.broken" &&
        cp "$CASE/pins.broken" "$CASE/pins.kept" || exit 1
    machine_tool_case "without claude" CLAUDE_VERSION 0.0.0 "not run: claude wanted 0.0.0, found none"
}
case_install_guest() {
    local suite=scripts/test-tarball-install-vm.sh
    install_row() { awk -F '\t' -v name="$suite" '$1 == name { print $2, $3 }' "$OUT/verdicts"; }
    real_places
    echo 215 >"$CASE/money"
    jobs_are ok
    cp "$WORK/stand-ins/login/sshd" "$MB/sshd-bin"
    ask google
    check "install-guest: control: a run without the install suite starts no guest" test ! -e "$MB/sshd-config"
    printf 'js\t%s\n' "$suite" >"$CASE/jobs"
    ask google
    check "install-guest: the suite passes in the guest the run made" test "$(install_row)" = "pass 0"
    check "install-guest: the guest listens on this machine only" grep -qx 'ListenAddress 127.0.0.1' "$MB/sshd-config"
    check "install-guest: the guest's ssh server is stopped" test -s "$MB/sshd-pid" -a -e /proc/self/cwd -a ! -e "/proc/$(cat "$MB/sshd-pid")/cwd"
    check "install-guest: nothing is left" clean_machine "$MB"
    : >"$MB/sshd-fails"
    ask google
    check "install-guest: without a guest the suite is red" test "$(install_row)" = "red 3"
    check "install-guest: nothing is left of a half-made guest" clean_machine "$MB"
    rm "$MB/sshd-fails" && : >"$MB/sshd-stays"
    ask google
    check "install-guest: a server that will not stop leaves the machine marked" test -e "${MB%/*}/.offbox-unclean"
    kill "$(cat "$MB/sshd-pid")"
    rm -rf "${MB%/*}/.offbox-unclean" "$MB/sshd-stays" "$MB/sshd-bin" "$MB/sshd-config" "$MB"/kept-*
    : >"$MB/sshd-mute" && cp "$WORK/stand-ins/login/sshd" "$MB/sshd-bin"
    ask google
    check "install-guest: a server that leaves no pid file leaves the machine marked" test -e "${MB%/*}/.offbox-unclean"
    rm -rf "${MB%/*}/.offbox-unclean" "$MB/sshd-mute" "$MB/sshd-bin" "$MB/sshd-config" "$MB"/kept-*
    printf 'active\ninactive\n' >"$MB/ssh-state"
    ask google
    check "install-guest: the system ssh service is masked before it is installed" test "$(tr '\n' ' ' <"$MB/ssh-calls")" = "mask install "
    check "install-guest: a system ssh service that does not stop gives no guest" test ! -e "$MB/sshd-config" -a "$(install_row)" = "red 3"
    check "install-guest: and leaves the machine marked" test -e "${MB%/*}/.offbox-unclean"
}
case_install_fails() {
    local name="${1:-}"
    real_places
    echo 215 >"$CASE/money"
    jobs_are ok
    : >"$MB/gone-fish"
    ask google
    check "install-fails: a download is missing" nothing 75 "no result from a test machine (google: Google is closed: the money is used up; boat: cannot download fish 3.7.0-1, $(kept_at))"
    rm "$MB/gone-fish"
    : >"$MB/other-zsh"
    ask google
    check "install-fails: a wrong SHA-256" nothing 75 "no result from a test machine (google: Google is closed: the money is used up; boat: zsh 5.9-6ubuntu2 is not the pinned package, $(kept_at))"
    check "install-fails: no user was made" test ! -e "$MB/numbers"
    rm "$MB/other-zsh" && echo 17 >"$CASE/money" && : >"$M1/none" && grep -v '^fish ' "$M1/packages" >"$M1/new" && mv "$M1/new" "$M1/packages"
    ask google
    check "install-fails: missing on all of Google, Boat counts" ran_at boat
    check "install-fails: the tool is named" grep -qx "google-pool: g1 refuses the run: the machine has no fish" "$CASE/err"
}

made_up_account() {
    [ -f "$REAL_HOME/.himmel-made-up-account" ] && return 0
    SKIPPED=$((SKIPPED + 1))
    echo "SKIP $1: this account is not marked as made up"
    return 1
}
own_folder() {
    [ ! -d "$REAL_HOME/$1" ] || return 0
    case "$1" in */*) own_folder "${1%/*}" || return 1 ;; esac
    mkdir "$REAL_HOME/$1" && MADE=("$1" ${MADE[@]+"${MADE[@]}"})
}
take_home() {
    local label=$1 path
    shift
    MADE=() TAKEN=()
    for path in "$@"; do
        if [ -e "$REAL_HOME/$path" ] || [ -L "$REAL_HOME/$path" ]; then
            check "$label: $path is already there" false
            return 1
        fi
    done
    TAKEN=("$@")
    for path in "$@"; do own_folder "${path%/*}" || { check "$label: the folder of $path" false; return 1; }; done
}
give_home() {
    local path
    for path in "${TAKEN[@]}"; do rm -rf "${REAL_HOME:?}/$path"; done
    for path in ${MADE[@]+"${MADE[@]}"}; do rmdir "$REAL_HOME/$path" 2>/dev/null; done
}
case_real_home_kept() {
    local out name
    made_up_account real-home-kept || return 0
    take_home real-home-kept .himmel/vm .local/bin/boat || return 0
    mkdir "$REAL_HOME/.himmel/vm" && echo kept | tee "$REAL_HOME/.himmel/vm/file" >"$REAL_HOME/.local/bin/boat"
    for name in real-boat-program real-account-setting; do
        out=$(bash "$HERE/test-pr-check-offbox.sh" "$name" 2>&1)
        rc=$?
        case "$name" in
            real-boat-program) check "real-home-kept: a case fails when something is in its place" test "$rc" = 1 -a -n "$(grep '^FAIL real-boat-program: .himmel/vm is already there' <<<"$out")" ;;
            *) check "real-home-kept: a case passes beside other files" test "$rc" = 0 ;;
        esac
        check "real-home-kept: $name: the files are whole" test "$(cat "$REAL_HOME/.himmel/vm/file" "$REAL_HOME/.local/bin/boat")" = $'kept\nkept'
    done
    give_home
}
real_client() {
    own_anchor
    cp "$HERE/pr-check-offbox.sh" "$CLIENT" && publish "$CASE_NAME"
}
in_account() { (cd "$WT" && env -i PATH="$PATH" HOME="$CASE/moved" HIMMEL_REPO="$ANCHOR" ${SEAMS[@]+"${SEAMS[@]}"} "$CLIENT_BASH" "$CLIENT" "$@") >"$CASE/stdout" 2>"$CASE/err"; rc=$?; }
case_real_account_setting() {
    local value
    made_up_account real-account-setting || return 0
    take_home real-account-setting .himmel/config.json || return 0
    real_client
    mkdir -p "$CASE/moved/.himmel"
    for value in google boat-google; do
        echo '{"policy":{"PREPUBLISH_OFFBOX":"'"$value"'"}}' >"$CASE/moved/.himmel/config.json"
        rm -f "$REAL_HOME/.himmel/config.json"
        in_account place
        check "real-account-setting: $value only in a moved home counts for nothing" test "$rc" = 0 -a ! -s "$CASE/stdout"
        cp "$CASE/moved/.himmel/config.json" "$REAL_HOME/.himmel/config.json"
        in_account place
        check "real-account-setting: control: $value in both counts" test "$(cat "$CASE/stdout")" = "$value"
    done
    echo '{"policy":{"PREPUBLISH_TESTS_HERE":"off"}}' >"$REAL_HOME/.himmel/config.json" && rm "$CASE/moved/.himmel/config.json"
    SEAMS=(HIMMEL_POLICY_FOLLOWS_HOME=1)
    in_account tests-here
    check "real-account-setting: tests-here: off in the account's own file counts from an empty home that asks to be followed" test "$rc $(cat "$CASE/stdout")" = "0 off"
    SEAMS=()
    give_home
}
real_ask() {
    RUNS=$((RUNS + 1)) OUT="$CASE/out$RUNS"
    in_account run --mode all --order "$1" --boat-secs 4200 --base "$BASE" --head "$(git -C "$WT" rev-parse HEAD)" --jobs-file "$CASE/jobs" --jobs 1 --js-jobs 1 --out "$OUT"
}
real_setting() { jq -n --arg order "$2" --arg key "$3" '{policy: ({PREPUBLISH_OFFBOX: $order} + if $key == "" then {} else {PREPUBLISH_GOOGLE_HOSTKEY: $key} end)}' >"$1/.himmel/config.json"; }
case_real_machine_list() {
    local order label moved_key
    moved_key="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI$(printf 'N%.0s' $(seq 43))"
    made_up_account real-machine-list || return 0
    take_home real-machine-list .himmel/config.json .himmel/state/google-pool.json .himmel/state/never-boat .local/bin/ssh || return 0
    real_places
    real_client
    mkdir -p "$CASE/moved/.himmel/state" "$CASE/moved/.local/bin" "$CASE/moved/leases"
    program "$REAL_HOME/.local/bin/ssh" 'echo "$*" >>"'"$CASE"'/account.log"
for word in "$@"; do case "$word" in UserKnownHostsFile=*) cat "${word#*=}" >>"'"$CASE"'/known" ;; esac; done
exec "'"$CASE"'/home/.local/bin/ssh" "$@"'
    program "$CASE/moved/.local/bin/ssh" 'echo "$*" >>"'"$CASE"'/moved.log"; exit 255'
    jq '.machines = [{name: "own", address: "203.0.113.1"}]' "$POOL" >"$REAL_HOME/.himmel/state/google-pool.json"
    echo 17.5 >"$CASE/moved/money"
    jq --arg d "$CASE/moved" '.lease_dir = $d + "/leases" | .money_file = $d + "/money" | .machines = [{name: "other", address: "203.0.113.8"}]' "$POOL" >"$CASE/moved/.himmel/state/google-pool.json"
    echo '70002 70003' >"$REAL_HOME/.himmel/state/never-boat" && echo 70001 >"$CASE/moved/.himmel/state/never-boat"
    cp "$CASE/home/.gitconfig" "$CASE/moved/.gitconfig"
    jobs_are ok
    for order in google boat-google; do
        label="real-machine-list: $order"
        rm -f "$CASE/account.log" "$CASE/known"
        real_setting "$REAL_HOME" "$order" "$HOSTKEY" && real_setting "$CASE/moved" "$order" "$moved_key"
        real_ask "$order"
        check "$label: the account's own machine gives the result" ran_at google
        check "$label: the other machine is never asked" test ! -e "$CASE/moved.log" -a -z "$(grep 203.0.113.8 "$CASE/account.log")"
        check "$label: only the account's own host key is used" test "$(sort -u "$CASE/known")" = "himmel-last-check $HOSTKEY"
        check "$label: the audit line has the machine and its address" audit_is '[.place, .machine, .address, .outcome] | join(" ")' "google own 203.0.113.1 finished"
        check "$label: the output has them too" grep -qx "google-pool: leased own 203.0.113.1" "$CASE/err"
        check "$label: the never-to-Boat list of the moved home doesn't count" test -z "$(grep 'may not go to Boat' "$CASE/err")"
        rm "$CASE/account.log"
        real_setting "$REAL_HOME" "$order" ""
        real_ask "$order"
        check "$label: the host key only in the moved home" grep -q "^OFFBOX not run at google: Google is closed: the host key of our machines isn't set$" "$CASE/err"
        check "$label: then no machine is asked" test ! -e "$CASE/account.log" -a ! -e "$CASE/moved.log"
    done
    real_setting "$REAL_HOME" google "$HOSTKEY"
    echo 70001 >"$REAL_HOME/.himmel/state/never-boat" && echo 70002 >"$CASE/moved/.himmel/state/never-boat"
    for order in google boat-google; do
        real_ask "$order"
        check "real-machine-list: $order: a ticket on the account's own list" grep -qx "OFFBOX not run at boat: this change may not go to Boat" "$CASE/err"
    done
    give_home
}
case_real_boat_program() {
    made_up_account real-boat-program || return 0
    take_home real-boat-program .himmel/vm .himmel/state/never-boat .local/bin/boat || return 0
    real_places
    real_client
    mkdir -p "$REAL_HOME/.himmel/vm" "$CASE/moved/.himmel" "$CASE/first" "$CASE/other-tmp"
    echo '70002 70003' >"$REAL_HOME/.himmel/state/never-boat"
    cp -R "$CASE/home/.himmel/vm/." "$REAL_HOME/.himmel/vm/" && cp -R "$CASE/home/.himmel/vm" "$CASE/moved/.himmel/vm"
    program "$REAL_HOME/.local/bin/boat" 'echo "$HOME $TMPDIR" >>"'"$CASE"'/account.log"; exec "'"$CASE"'/home/.local/bin/boat" "$@"'
    program "$CASE/first/boat" 'echo "$*" >>"'"$CASE"'/other.log"; exit 1'
    no_boat
    jobs_are ok
    cp "$CASE/home/.gitconfig" "$CASE/moved/.gitconfig"
    SEAMS=(PATH="$CASE/first:$PATH" TMPDIR="$CASE/other-tmp" HIMMEL_BOAT_STATE="$CASE/moved/.himmel/vm/boat" HIMMEL_BOAT_BIN="$CASE/first/boat")
    real_ask google
    check "real-boat-program: the account's own program is asked, with the account's own folders" test "$(sort -u "$CASE/account.log")" = "$REAL_HOME $REAL_HOME"
    check "real-boat-program: the other one never" test ! -e "$CASE/other.log"
    check "real-boat-program: its answer was read" grep -q "Boat's plan has 10 hours left" "$CASE/err"
    give_home
}

STATION_CASES="relay-starts-nothing raw-kept all-busy list-broken raw-kept-patched listed change-over left-out-no-start replay-job shipped-rows-are-sent recorded-session broken-logs start-refused test-variable-refused order code-against-log boat-hours
left-out-boat-only loose-files foreign-code deny-list left-out-answers result-argument-refused raw-key-named rows-are-sound suite-missing plain-script-sign stopped-early-signs js-logs commands-end log-too-large skips fast-record limit-cut late-loss
boat-not-measured tests-here nothing-leaves off-is-silent batch-named-second env-does-not-enable symlinked-config-is-off login-in-origin branch-row-ignored fenced-quoted-name diff-fails place account-setting second-try
left-out-setting lint-at-setting"
STATION_ALONE_CASES="real-account-setting"
GUEST_CASES="plugin-packages-limit lint-job guest-limit vanishing-folder js-writes timed-jobs unclean-machine setup-git install-guest plugin-packages-guest plugin-packages js-again-limit left-repository js-wave-limit
js-clean-limit js-wave-cut old-runner-cut js-setup-limit js-restore-limit next-machine plugin-packages-mark shell-look-limit plugin-packages-output programs-way mounted-places machine-tools js-claim machine-refused google-run red-jobs programs-apart programs-copy
programs-links daily-batch cached-tool-changed shell-stop warm-other-worktree replay-machine edited-suite-stays stopped-early js-one-lane replay-own-box unlisted-stays audit-line interrupted boat-run own-lines js-setup
js-setup-fails install-fails all-skipped shell-isolation replay-box programs-modes root-guest-refused plugin-packages-fail user-broken-off"
ACCOUNT_CASES="real-machine-list real-boat-program real-home-kept"
run_cases() {
    local c
    for c in "$@"; do
        case " $STATION_CASES $STATION_ALONE_CASES $GUEST_CASES $ACCOUNT_CASES " in *[[:space:]]"$c"[[:space:]]*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac
        new_case "$c$SUFFIX"
        "case_${c//-/_}"
        rm -rf "$CASE"
    done
}
run_lanes() {
    local lane c log
    rm -rf "$WORK"/lane[0-5].finished "$WORK/taken"
    mkdir "$WORK/taken"
    for lane in 0 1 2 3 4 5; do
        (
            for c in "$@"; do
                ! mkdir "$WORK/taken/$c" 2>/dev/null || run_cases "$c"
            done
            : >"$WORK/lane$lane.finished"
        ) >"$WORK/lane$lane.log" 2>&1 &
    done
    wait
    for c in "$@"; do
        [ -d "$WORK/taken/$c" ] || { FAILED=$((FAILED + 1)); echo "FAIL case $c did not run"; }
    done
    for lane in 0 1 2 3 4 5; do
        log="$WORK/lane$lane.log"
        [ -e "$WORK/lane$lane.finished" ] || echo "FAIL lane $lane did not finish" >>"$log"
        cat "$log"
        PASSED=$((PASSED + $(grep -c '^PASS ' "$log"))) FAILED=$((FAILED + $(grep -c '^FAIL ' "$log"))) SKIPPED=$((SKIPPED + $(grep -c '^SKIP ' "$log")))
    done
    grep -h '^FAIL ' "$WORK"/lane[0-5].log
}
guest_part() {
    local part=$1 n=0 c cases=()
    shift
    for c in "$@"; do
        if [ "$part" = all ] || [ $((n % 3 + 1)) = "$part" ]; then cases+=("$c"); fi
        n=$((n + 1))
    done
    run_lanes "${cases[@]}"
}
guest_only() {
    if [ "$(uname -s)" != Linux ] || [ "$(id -u)" = 0 ]; then
        SKIPPED=$((SKIPPED + 1))
        echo "SKIP the guest cases: the guest needs Linux and a user other than root"
    else
        "$@"
    fi
}

build_tree && build_tools && build_anchor || { echo "FAIL set-up"; exit 1; }
BASE="$(git -C "$WORK/tree" rev-parse HEAD)" && git clone -q --bare "$WORK/tree" "$WORK/public.git" && git clone -q "$WORK/public.git" "$WORK/template" &&
    git -C "$WORK/template" remote set-url origin git@github.com:acme/repo.git && build_stand_ins && build_answer && extend_anchor || { echo "FAIL set-up"; exit 1; }
publish anchor
user="$(id -un)" && eval "REAL_HOME=~$user"

SUFFIX=""
if [ "${1:-}" = guest-cases ]; then
    part=${2:-all}
    case "$#:$part" in
        [12]:all|2:[123]) ;;
        *) echo "test-pr-check-offbox.sh: guest-cases takes 1, 2 or 3" >&2; exit 2 ;;
    esac
    # shellcheck disable=SC2086
    guest_only guest_part "$part" $GUEST_CASES
elif [ "$#" -gt 0 ]; then
    run_cases "$@"
else
    # shellcheck disable=SC2086
    run_lanes $STATION_CASES
    # shellcheck disable=SC2086
    run_cases $STATION_ALONE_CASES
    # shellcheck disable=SC2086
    guest_only run_cases $ACCOUNT_CASES
    if [ -x /bin/bash ] && [ "$(/bin/bash -c 'echo "${BASH_VERSINFO[0]}"')" = 3 ]; then
        CLIENT_BASH=/bin/bash SUFFIX=-bash3
        # shellcheck disable=SC2086
        run_lanes $STATION_CASES
        # shellcheck disable=SC2086
        run_cases $STATION_ALONE_CASES
    fi
fi
printf '%s' "$FAILED_ROWS"
echo "pr-check-offbox: $PASSED passed, $FAILED failed, $SKIPPED skipped"
[ "$FAILED" = 0 ]
