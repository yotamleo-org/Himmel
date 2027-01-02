#!/usr/bin/env bash
# Suite for scripts/codex/hook-trust-probe.mjs against a stand-in codex; never touches ~/.codex.
# Promise: a himmel hook entry that Codex skips as unapproved would be reported as trusted, or an unreadable answer as a clean one.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PROBE="$HERE/hook-trust-probe.mjs"
command -v node >/dev/null 2>&1 || { echo "SKIP test-hook-trust-probe: no node"; exit 0; }
# shellcheck source=../tests/testlib-codex-hook-stub.sh
. "$HERE/../tests/testlib-codex-hook-stub.sh"

T="$(mktemp -d -t hook-trust-probe.XXXXXX)" || { echo "FAIL: mktemp -d failed"; exit 1; }
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/repo/.codex" "$T/bare"
echo '{}' > "$T/repo/.codex/hooks.json"
codex_stub_make "$T/codex"
export HIMMEL_CODEX_BIN="$T/codex"

failures=0
check() {
    local name="$1" want_rc="$2" want_line="$3" checkout="$4" out rc=0
    out="$(CODEX_HOME="$T/home" node "$PROBE" "$checkout" 2>&1)" || rc=$?
    if [ "$rc" = "$want_rc" ] && grep -E -- "$want_line" <<< "$out" >/dev/null; then
        printf '  PASS  %s\n' "$name"
    else
        printf '  FAIL  %s (rc %s)\n%s\n' "$name" "$rc" "$out"; failures=$((failures+1))
    fi
}
home() { rm -rf "${T:?}/home"; codex_stub_home "$T/home" "$@"; }

tab=$'\t'
guard="$(codex_stub_hook project - trusted pre_tool_use:0:0 'bash run-hook.sh --sandbox block-git-stash.sh+block-read-secrets.sh')"
stale="$(codex_stub_hook project - modified pre_tool_use:0:0 'bash run-hook.sh --sandbox block-git-stash.sh+block-read-secrets.sh')"
plug="$(codex_stub_hook plugin himmel-ops@himmel trusted stop:0:0 'sh /x/himmel-scope.sh; bash /x/pin.sh')"
newplug="$(codex_stub_hook plugin himmel-ops@himmel untrusted stop:0:0 'sh /x/himmel-scope.sh; bash /x/pin.sh')"
foreign="$(codex_stub_hook plugin other@elsewhere modified stop:0:0 'x.sh')"
user="$(codex_stub_hook user - untrusted stop:0:0 'x.sh')"

home "$guard" "$plug" "$foreign" "$user"
check "all himmel entries trusted; foreign and user entries ignored" 0 "^trusted${tab}2\$" "$T/repo"
home "$(codex_stub_hook project - managed pre_tool_use:0:0 'a.sh')"
check "a managed entry counts as approved" 0 "^trusted${tab}1\$" "$T/repo"
home "$stale" "$plug"
check "a modified project entry is named with its guards" 10 \
    "^off${tab}project${tab}modified${tab}pre_tool_use:0:0${tab}Bash${tab}block-git-stash.sh block-read-secrets.sh\$" "$T/repo"
home "$(codex_stub_hook project - modified pre_tool_use:0:0 'bash run-hook.sh --sandbox chain:before')"
check "an entry whose chain cannot be read is named with the chain" 10 "${tab}Bash${tab}chain:before\$" "$T/repo"
printf 'before 60 Bash: block-git-stash.sh block-read-secrets.sh\n' > "$T/repo/.codex/hook-chains.conf"
check "an entry that names a chain is named with its guards" 10 "${tab}Bash${tab}block-git-stash.sh block-read-secrets.sh\$" "$T/repo"
home "$guard" "$newplug"
check "an untrusted himmel plugin entry is named" 10 \
    "^off${tab}plugin${tab}untrusted${tab}himmel-ops@himmel stop:0:0${tab}Bash${tab}pin.sh\$" "$T/repo"
home "$(codex_stub_hook project - sideways pre_tool_use:0:0 'a.sh')"
check "an unknown trust status is not checked" 3 'unrecognized trust status' "$T/repo"
home "$plug"
check "a checkout whose project entries are not listed is not checked" 3 'no project hook entry' "$T/repo"
home "$newplug"
check "beside an unapproved entry it is a note, so an update says one thing" 10 "^note${tab}Codex lists no project hook entry" "$T/repo"
home
check "an empty hook list is not checked" 3 'no himmel hook entry' "$T/bare"
printf '{"data":[{"cwd":"/s","hooks":[],"errors":[{"path":"p","message":"bad json"}]}]}' > "$T/home/hooks-list.json"
check "a hook load error is not checked" 3 'hook load error: bad json' "$T/bare"
printf '{"nope":true}' > "$T/home/hooks-list.json"
check "an unknown answer shape is not checked" 3 'unrecognized hooks/list answer' "$T/repo"

printf '#!/bin/sh\nread -r _; echo "{\\"id\\":1,\\"error\\":{\\"message\\":\\"no such method\\"}}"; cat >/dev/null\n' > "$T/refuse"
printf '#!/bin/sh\nexit 7\n' > "$T/dies"
printf '#!/bin/sh\nexec sleep 30\n' > "$T/hangs"
chmod +x "$T/refuse" "$T/dies" "$T/hangs"
HIMMEL_CODEX_BIN="$T/refuse" check "a refused request is not checked" 3 'refused the request: no such method' "$T/repo"
HIMMEL_CODEX_BIN="$T/dies" check "an app-server that exits is not checked" 3 'exited \(7\)' "$T/repo"
HIMMEL_CODEX_BIN="$T/hangs" HIMMEL_CODEX_HOOK_PROBE_TIMEOUT=1 check "a silent app-server times out" 3 'no answer in 1s' "$T/repo"
HIMMEL_CODEX_BIN="$T/no-such-codex" check "a missing codex is not checked" 3 'cannot run .*ENOENT' "$T/repo"

if [ "$failures" -eq 0 ]; then echo "ALL PASS"; else echo "$failures FAILURE(S)"; exit 1; fi
