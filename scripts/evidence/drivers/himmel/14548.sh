#!/usr/bin/env bash
# evidence: a session file that disappears while the usage numbers are counted no longer fails the run (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/usage/window-pass.mjs::if (isGone(path)) continue;
# not-shown: a file that is there and cannot be read, which still fails the run (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || { echo "setup: no checkout"; exit 2; }
repo="$PWD"
for t in node jq stat; do command -v "$t" >/dev/null 2>&1 || { echo "setup: $t is not on PATH"; exit 2; }; done
w="$(mktemp -d "${TMPDIR:?}/ev-14548.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" TZ=UTC
s=aaaaaaaa-5555-4555-8555-00000000000
mkdir -p "$HOME" "$w/bin"
: > "$w/ledger.jsonl"
node="$(command -v node)"
real_stat="$(command -v stat)"

cat > "$w/vanish.cjs" <<'V'
const fs = require('node:fs');
const { syncBuiltinESMExports } = require('node:module');
const open = fs.openSync;
fs.openSync = (path, ...rest) => {
  if (String(path) === process.env.VANISH) fs.rmSync(path, { force: true });
  return open(path, ...rest);
};
syncBuiltinESMExports();
V
# shellcheck disable=SC2016  # the stubs' own $vars
printf '#!/usr/bin/env bash\ncase "$*" in *"%%s %%Y %%n"*|*"%%z %%m %%N"*) rm -f "$VANISH" ;; esac\nexec "%s" "$@"\n' "$real_stat" > "$w/bin/stat"
# shellcheck disable=SC2016  # the stubs' own $vars
printf '#!/usr/bin/env bash\ncase "$*" in *window-pass.mjs*) exec "%s" --require "%s" "$@" ;; esac\nexec "%s" "$@"\n' "$node" "$w/vanish.cjs" "$node" > "$w/bin/node"

collect() {
    local stub="$1" p="$w/$1/projects/slug" f n rc=0 calls
    mkdir -p "$p" "$w/$stub/bin"
    cp "$w/bin/$stub" "$w/$stub/bin/$stub"; chmod +x "$w/$stub/bin/$stub"
    for n in 1 2; do
        printf '{"type":"assistant","sessionId":"%s","timestamp":"2026-11-04T10:00:00Z","requestId":"r%s","message":{"id":"m%s","model":"claude-opus-5-5","content":[],"usage":{"input_tokens":1000,"output_tokens":100}}}\n' "$s$n" "$n" "$n" > "$p/$s$n.jsonl"
    done
    f="$p/${s}2.jsonl"
    VANISH="$f" PATH="$w/$stub/bin:$PATH" bash "$repo/scripts/usage/usage-compute.sh" --projects "$w/$stub/projects" --ledger "$w/ledger.jsonl" --store "$w/$stub/store" --budget-seconds 0 > "$w/$stub/log" 2>&1 || rc=$?
    [ ! -e "$f" ] || { echo "setup: the file was not removed"; exit 2; }
    bash "$repo/scripts/usage/usage-read.sh" --store "$w/$stub/store" --phase-cost > "$w/$stub/rows" 2>/dev/null || { echo "the usage reader failed"; return 1; }
    calls="$(jq -s 'map(.calls) | add // 0' "$w/$stub/rows")"
    echo "exit $rc, calls counted from the session that stayed: $calls"
    [ "$rc" = 0 ] && [ "$calls" = 1 ]
}

ok=1
echo "== one of two session files disappears before its size is read"
collect stat || ok=0
echo "== one of two session files disappears before its content is read"
collect node || ok=0
[ "$ok" = 1 ] || fail "the run did not get past a file that disappeared"
echo "EVIDENCE-CLAIM holds"
