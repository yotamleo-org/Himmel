#!/usr/bin/env bash
# evidence: the safe-command check no longer approves a run of the deleted peer jobs program, even where its old allow rule matched
# verify: fix
# not-shown: the Go port of the check; its own Go test shows it answers the same line instead of handing it to this script
# not-shown: core/internal/guards/ported.sha256 only records which script version the Go port matches
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo="$(pwd)"
w="$(mktemp -d "${TMPDIR:?}/ev-14679.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
w="$(cd "$w" && pwd -P)" || fail "no scratch directory"
case "$w" in *[!A-Za-z0-9._/+-]*) fail "the scratch path holds characters a command path never had, so the old rule could not match" ;; esac
export HOME="$w"
g() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.name=t -c user.email=t@t "$@" > /dev/null 2>&1; }

a="$w/a"; bin="$w/bin"; cwd="$w/cwd"
mkdir -p "$a/scripts/peer-bridge" "$a/scripts/telegram" "$bin" "$cwd" || fail "no fixture folders"
printf 'export {};\n' > "$a/scripts/peer-bridge/jobs.ts"
printf 'export {};\n' > "$a/scripts/telegram/bus.ts"
printf '[test]\n' > "$a/bunfig.toml"
printf '#!/bin/sh\nexit 0\n' > "$bin/bun"; chmod +x "$bin/bun"
if ! { g init -q -b main "$a" && g -C "$a" add -A && g -C "$a" commit -qm base; }; then fail "no fixture repository"; fi
echo "fixture: a clean main checkout W that still holds the jobs program, and a bun on PATH"

answer() {
    local payload out
    payload="$(jq -cn --arg c "$cwd" --arg cmd "$1" '{tool_name: "Bash", cwd: $c, tool_input: {command: $cmd}}')" || fail "no payload"
    out="$(printf '%s' "$payload" | HIMMEL_REPO="$a" PATH="$bin:$PATH" bash "$repo/scripts/hooks/auto-approve-safe-bash.sh" 2> /dev/null)"
    case "$out" in *'"permissionDecision":"allow"'*) echo allow ;; *) echo "no answer" ;; esac
}

for sub in list "capacity goomal" "show J7"; do
    got="$(answer "$bin/bun $a/scripts/peer-bridge/jobs.ts $sub")"
    echo "bun W/scripts/peer-bridge/jobs.ts $sub -> $got"
    [ "$got" = "no answer" ] || fail "the check still approves the peer jobs program ($sub)"
done

got="$(answer "ls $cwd")"
echo "ls -> $got"
[ "$got" = allow ] || fail "the check no longer approves a plain ls, so it did not run"
echo "EVIDENCE-CLAIM holds"
exit 0
