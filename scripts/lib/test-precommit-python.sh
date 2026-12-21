#!/usr/bin/env bash
# Promise: the pre-commit Python resolver picks only a Python that really imports PyYAML (hook, shebang, uv/pipx, -I, -P -E, or -E on 3.9/3.10, whose probe and stdin consumers strip the empty/cwd sys.path entry before any non-builtin import) and fails closed with an install hint otherwise.
# shellcheck disable=SC2016
set -u

HERE="$(CDPATH='' cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$HERE/precommit-python.sh"
. "$HERE/himmel-tmp.sh" || exit 2
T="$(himmel_tmp_mkdir precommit-python-test)" || exit 2
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0

check() {
    if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); echo "  ok   $1"
    else FAIL=$((FAIL + 1)); echo "  FAIL $1 (want '$3', got '$2')"; fi
}

mkstub() {
    printf '#!/bin/sh\n%s\n' "$2" > "$1"
    chmod +x "$1"
}

mkdir -p "$T/bin" "$T/home" "$T/empty"
PROBE_CODE='import sys; sys.path = [p for p in sys.path if p not in ("", ".")]; import yaml'
PROBE='p=; for a in "$@"; do [ "$p" = -c ] && [ "$a" = '"'$PROBE_CODE'"' ] && exit 0; p=$a; done; exit 1'
mkstub "$T/python-yaml" "$PROBE"
mkstub "$T/python-noyaml" 'exit 1'
mkstub "$T/bin/python3" 'exit 1'
mkdir -p "$T/sysbin"
for tool in bash sh env sed head cat dirname git grep; do
    src="$(command -v "$tool" 2>/dev/null)" && ln -s "$src" "$T/sysbin/$tool"
done
mkstub "$T/sysbin/python3" 'exit 1'
BASEPATH="$T/sysbin"

resolve() {
    env -i HOME="$T/home" PATH="$1" PRECOMMIT_PYTHON_BREW_BIN="$T/none" UV_TOOL_DIR="$T/empty" PIPX_LOCAL_VENVS="$T/empty" \
        PRECOMMIT_PYTHON_HOOK_FILE="${2:-$T/no-hook}" \
        bash -c '. "$1" && precommit_python_resolve && printf "%s\n" "${PRECOMMIT_PY_CMD[*]}"' _ "$LIB" 2>"$T/err"
}

echo "== hook INSTALL_PYTHON under the bare GUI PATH"
check "RED: bare python3 -I lacks yaml" "$(env -i PATH="$BASEPATH" python3 -I -c 'import yaml' >/dev/null 2>&1 && echo yes || echo no)" "no"
printf '#!/bin/sh\nINSTALL_PYTHON=%s\n' "$T/python-yaml" > "$T/hook-plain"
printf '#!/bin/sh\nINSTALL_PYTHON="%s"\n' "$T/python-yaml" > "$T/hook-quoted"
printf '#!/bin/sh\nINSTALL_PYTHON=%s\n' "$T/python-noyaml" > "$T/hook-bad"
check "plain value" "$(resolve "$BASEPATH" "$T/hook-plain")" "$T/python-yaml -I"
check "quoted value" "$(resolve "$BASEPATH" "$T/hook-quoted")" "$T/python-yaml -I"
check "hook python without yaml is rejected" "$(resolve "$BASEPATH" "$T/hook-bad" || echo FAILED)" "FAILED"

echo "== pre-commit shebang"
mkdir -p "$T/pcbin"
printf '#!%s\nprint(1)\n' "$T/python-yaml" > "$T/pcbin/pre-commit"; chmod +x "$T/pcbin/pre-commit"
check "script shebang" "$(resolve "$T/pcbin:$BASEPATH")" "$T/python-yaml -I"
mkdir -p "$T/pcenv"
mkstub "$T/pcenv/python3.12" "$PROBE"
printf '#!/usr/bin/env -S python3.12 -E\n' > "$T/pcenv/pre-commit"; chmod +x "$T/pcenv/pre-commit"
check "env -S shebang" "$(resolve "$T/pcenv:$BASEPATH")" "$T/pcenv/python3.12 -I"
mkdir -p "$T/pcsp/with space"
mkstub "$T/pcsp/with space/python" "$PROBE"
printf '#!%s/pcsp/with space/python\n' "$T" > "$T/pcsp/pre-commit"; chmod +x "$T/pcsp/pre-commit"
check "unflagged path with a space" "$(resolve "$T/pcsp:$BASEPATH")" "$T/pcsp/with space/python -I"
mkdir -p "$T/pcbinary" "$T/pcnoshebang"
printf 'MZ\000\001binary-shim\n' > "$T/pcbinary/pre-commit"; chmod +x "$T/pcbinary/pre-commit"
check "binary shim is skipped" "$(resolve "$T/pcbinary:$BASEPATH" || echo FAILED)" "FAILED"
printf 'touch "%s/ran-binary"; exit 0\n' "$T" > "$T/pcnoshebang/pre-commit"; chmod +x "$T/pcnoshebang/pre-commit"
check "headerless script is skipped" "$(resolve "$T/pcnoshebang:$BASEPATH" || echo FAILED)" "FAILED"
check "headerless script never executed" "$([ -e "$T/ran-binary" ] && echo ran || echo clean)" "clean"
mkdir -p "$T/pcsh"
printf '#!/bin/sh\nexit 0\n' > "$T/pcsh/pre-commit"; chmod +x "$T/pcsh/pre-commit"
check "non-python shebang is skipped" "$(resolve "$T/pcsh:$BASEPATH" || echo FAILED)" "FAILED"

echo "== uv and pipx tool venvs"
mkdir -p "$T/uv/pre-commit/bin" "$T/pipx/pre-commit/bin"
cp "$T/python-yaml" "$T/uv/pre-commit/bin/python"
cp "$T/python-yaml" "$T/pipx/pre-commit/bin/python"
check "uv venv" "$(env -i HOME="$T/home" PATH="$BASEPATH" PRECOMMIT_PYTHON_BREW_BIN="$T/none" UV_TOOL_DIR="$T/uv" PIPX_LOCAL_VENVS="$T/empty" PRECOMMIT_PYTHON_HOOK_FILE="$T/no-hook" bash -c '. "$1" && precommit_python_resolve && echo "${PRECOMMIT_PY_CMD[*]}"' _ "$LIB" 2>/dev/null)" "$T/uv/pre-commit/bin/python -I"
check "pipx venv" "$(env -i HOME="$T/home" PATH="$BASEPATH" PRECOMMIT_PYTHON_BREW_BIN="$T/none" UV_TOOL_DIR="$T/empty" PIPX_LOCAL_VENVS="$T/pipx" PRECOMMIT_PYTHON_HOOK_FILE="$T/no-hook" bash -c '. "$1" && precommit_python_resolve && echo "${PRECOMMIT_PY_CMD[*]}"' _ "$LIB" 2>/dev/null)" "$T/pipx/pre-commit/bin/python -I"

echo "== python3 -P -E user-site fallback"
mkdir -p "$T/pe"
mkstub "$T/pe/python3" 'for a in "$@"; do [ "$a" = "-I" ] && exit 1; done; '"$PROBE"
check "-I lacks yaml, -P -E has it" "$(resolve "$T/pe:$BASEPATH")" "$T/pe/python3 -P -E"

echo "== python 3.9/3.10: no -P, user-site PyYAML via -E"
mkdir -p "$T/p39" "$T/cwdclean"
mkstub "$T/p39/python3" 'for a in "$@"; do case "$a" in -I) exit 1 ;; -P) exit 2 ;; esac; done; '"$PROBE"
check "-I and -P unavailable, -E has it" "$(cd "$T/cwdclean" && resolve "$T/p39:$BASEPATH")" "$T/p39/python3 -E"
check "stub rejects the old unscrubbed probe" "$(env -i "$T/p39/python3" -E -c 'import sys, yaml' >/dev/null 2>&1 && echo accepted || echo rejected)" "rejected"

echo "== fail closed"
rc=0; resolve "$T/bin:$BASEPATH" >/dev/null || rc=$?
check "no yaml anywhere fails" "$rc" "1"
check "install hint names pyyaml" "$(grep -c 'pip install --user pyyaml' "$T/err")" "1"
check "install hint names pre-commit" "$(grep -c 'uv tool install pre-commit' "$T/err")" "1"

echo "== lint-required-check-cancel under the bare GUI PATH"
LINT="$HERE/../ci/lint-required-check-cancel.sh"
mkdir -p "$T/wf"
printf 'on: [pull_request]\njobs:\n  build:\n    name: caf\xc3\xa9-check\n    runs-on: ubuntu-latest\n    steps: []\n' > "$T/wf/a.yml"
printf 'caf\xc3\xa9-check\n' > "$T/req.txt"
REALPY="$(bash -c '. "$1" && precommit_python_resolve && echo "${PRECOMMIT_PY_CMD[0]}"' _ "$LIB" 2>/dev/null)"
if [ -z "$REALPY" ] || ! env -i HOME="$T/home" "$REALPY" -I -c 'import yaml' >/dev/null 2>&1; then
    echo "  skip no yaml-capable python on this machine"
else
    printf '#!/bin/sh\nINSTALL_PYTHON=%s\n' "$REALPY" > "$T/hook-real"
    env -i HOME="$T/home" PATH="$BASEPATH" LC_ALL=C PRECOMMIT_PYTHON_HOOK_FILE="$T/hook-real" bash "$LINT" --required "$T/req.txt" "$T/wf/a.yml" >/dev/null 2>&1
    check "GREEN: non-ASCII workflow parses via hook python under LC_ALL=C" "$?" "0"
    env -i HOME="$T/home" PATH="$BASEPATH" PRECOMMIT_PYTHON_BREW_BIN="$T/none" PRECOMMIT_PYTHON_HOOK_FILE="$T/no-hook" UV_TOOL_DIR="$T/empty" PIPX_LOCAL_VENVS="$T/empty" bash "$LINT" --required "$T/req.txt" "$T/wf/a.yml" >/dev/null 2>&1
    check "RED: without the hook, bare PATH reports PyYAML missing" "$?" "2"
fi

echo "== planted cwd modules (yaml, json, datetime) never run"
REALPY3="$(command -v python3 2>/dev/null)"
if [ -z "$REALPY3" ] || ! "$REALPY3" -E -c 'import yaml' >/dev/null 2>&1; then
    echo "  skip no python3 with PyYAML under -E on this machine"
else
    mkdir -p "$T/planted" "$T/e39"
    for m in yaml json datetime; do printf 'raise RuntimeError("shadowed")\n' > "$T/planted/$m.py"; done
    check "RED: an unscrubbed -c probe is hijacked by cwd modules" "$(cd "$T/planted" && "$REALPY3" -E -c 'import sys, yaml' >/dev/null 2>&1 && echo ok || echo hijacked)" "hijacked"
    check "GREEN: the resolver probe ignores cwd modules" "$(cd "$T/planted" && bash -c '. "$1" && _ppy_ok "$2" -E && echo ok || echo hijacked' _ "$LIB" "$REALPY3")" "ok"
    printf '#!/bin/sh\nfor a in "$@"; do case "$a" in -I|-P) exit 2 ;; esac; done\nexec %s "$@"\n' "$REALPY3" > "$T/e39/python3"
    chmod +x "$T/e39/python3"
    ( cd "$T/planted" && env -i HOME="${HOME:-$T/home}" PATH="$T/e39:$BASEPATH" PRECOMMIT_PYTHON_BREW_BIN="$T/none" PRECOMMIT_PYTHON_HOOK_FILE="$T/no-hook" UV_TOOL_DIR="$T/empty" PIPX_LOCAL_VENVS="$T/empty" bash "$LINT" --required "$T/req.txt" "$T/wf/a.yml" >/dev/null 2>"$T/lint-err" )
    check "GREEN: lint-required-check-cancel under -E ignores planted cwd modules" "$?" "0"
    check "no planted module ran" "$(grep -c shadowed "$T/lint-err")" "0"
    cp "$HERE/../lint/skill-desc-yaml.py" "$T/planted/skill-desc-yaml.py"
    printf -- '---\ndescription: clean skill\n---\n' > "$T/planted/SKILL.md"
    "$REALPY3" -E "$T/planted/skill-desc-yaml.py" "$T/planted/SKILL.md" >/dev/null 2>"$T/sdy-err"
    check "GREEN: skill-desc-yaml.py under -E ignores planted script-dir modules" "$?" "0"
    check "no planted script-dir module ran" "$(grep -c shadowed "$T/sdy-err")" "0"
fi

echo "precommit-python: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
