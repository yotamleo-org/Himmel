#!/usr/bin/env bash
# Promise: a worker reaches LIVE in one call that never leaves a lock it cannot name.
set -uo pipefail

HERE="$(CDPATH='' cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=scripts/lib/scrub-git-env.sh disable=SC1091
. "$HERE/../lib/scrub-git-env.sh" 2>/dev/null || unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
# shellcheck source=scripts/lib/himmel-tmp.sh disable=SC1091
. "$HERE/../lib/himmel-tmp.sh" || exit 1
tmp="$(himmel_tmp_mkdir worker-start)" || exit 1
trap 'rm -rf "$tmp"' EXIT
fails=0
check() {
  if [ "$2" = "$3" ]; then echo "ok   - $1"
  else echo "FAIL - $1 (got '$2', want '$3')"; fails=$((fails + 1)); fi
}
contains() {
  case "$2" in
    *"$3"*) echo "ok   - $1" ;;
    *) echo "FAIL - $1 (no '$3' in: $2)"; fails=$((fails + 1)) ;;
  esac
}
mkrepo() {
  git init -q "$1" && git -C "$1" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
}

tree="$tmp/tree"
mkdir -p "$tree/scripts/handover/chief-kit" "$tree/scripts/lib"
mkrepo "$tree"
cp "$HERE/worker-start.sh" "$tree/scripts/handover/" 2>/dev/null
cp "$HERE/../lib/git-clean.sh" "$HERE/../lib/canon-path.sh" "$tree/scripts/lib/"
cat > "$tree/scripts/handover/queue-lock.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG/lock"
case "$1" in
  acquire)
    [ -e "$STUB_LOG/lock-held" ] && { echo "queue-lock: held by another session" >&2; exit 2; }
    echo "release-token: \`host-pid42\`" ;;
  release) [ -e "$STUB_LOG/release-fails" ] && exit 1 ;;
esac
exit 0
STUB
cat > "$tree/scripts/lib/usage-preflight.sh" <<'STUB'
#!/usr/bin/env bash
echo "diagnostic line" >&2
[ -e "$STUB_LOG/preflight-fails" ] && exit 1
if [ -f "$STUB_LOG/verdict" ]; then cat "$STUB_LOG/verdict"; else echo PROCEED; fi
STUB
cat > "$tree/scripts/handover/chief-kit/append-results.sh" <<'STUB'
#!/usr/bin/env bash
[ -e "$STUB_LOG/append-fails" ] && exit 1
printf '%s\n' "$2" >> "$STUB_LOG/bullet"
STUB

work="$tmp/work"
mkrepo "$work"
base="$(git -C "$work" rev-parse HEAD)"
git -C "$work" -c user.email=t@t -c user.name=t commit -q --allow-empty -m next
head="$(git -C "$work" rev-parse HEAD)"
doc="$tmp/doc.md"
printf '# doc\n\n## Results\n' > "$doc"

export STUB_LOG="$tmp/log"
reset() { rm -rf "$STUB_LOG"; mkdir -p "$STUB_LOG"; }
start() {
  local dir="$1"; shift
  OUT="$(cd "$dir" && bash "$tree/scripts/handover/worker-start.sh" "$@" 2>&1)"; RC=$?
}
logged() { cat "$STUB_LOG/$1" 2>/dev/null || true; }
nonzero() { if [ "$1" -ne 0 ]; then echo nonzero; else echo zero; fi; }

reset; start "$work" "$doc" "$base" effort=medium model=claude-sonnet-5-5
check "R7 success exits 0" "$RC" "0"
check "R7 exactly one bullet in the fixed text" "$(logged bullet)" \
  "LIVE — started, effort=medium model=claude-sonnet-5-5, lock release-token \`host-pid42\`; HEAD $head, base ancestor rc=0; usage-preflight PROCEED"
contains "R7 the token is printed for WRAP" "$OUT" "release-token: \`host-pid42\`"
contains "R7 HEAD is printed" "$OUT" "HEAD $head"
contains "R7 the verdict is printed" "$OUT" "usage-preflight PROCEED"
# shellcheck disable=SC2016
check "R7b the close-wrapped-worker release-token pattern matches" \
  "$(logged bullet | grep -c -E 'release-token[: \t]+`?[A-Za-z0-9_.-]+-pid[0-9]+`?')" "1"
# shellcheck disable=SC2016
check "R7b the scorecard live shape (backticked token, effort=, model=)" \
  "$(logged bullet | grep -E '`[^`]+`' | grep -F 'effort=' | grep -c -F 'model=')" "1"

reset
side="$(git -C "$work" -c user.email=t@t -c user.name=t commit-tree "HEAD^{tree}" -m side)"
start "$work" "$doc" "$side" effort=high model=m
check "R7 a non-ancestor base still exits 0" "$RC" "0"
contains "R7 a non-ancestor base reports rc=1" "$(logged bullet)" "base ancestor rc=1"

reset; : > "$STUB_LOG/lock-held"; start "$work" "$doc" "$base" effort=high model=m
check "R7 a held lock exits non-zero" "$(nonzero "$RC")" "nonzero"
check "R7 a held lock appends nothing" "$(logged bullet)" ""
contains "R7 a held lock prints the lock's message" "$OUT" "held by another session"

for f in append preflight; do
  reset; : > "$STUB_LOG/$f-fails"; start "$work" "$doc" "$base" effort=high model=m
  check "R7 a failing $f exits non-zero" "$(nonzero "$RC")" "nonzero"
  check "R7 a failing $f releases the lock" "$(logged lock | tail -n 1)" "release $doc host-pid42"
done
for v in BANK-STALE BANK-UNKNOWN; do
  reset; echo "$v" > "$STUB_LOG/verdict"; start "$work" "$doc" "$base" effort=high model=m
  check "R7 a $v verdict proceeds" "$RC" "0"
  contains "R7 a $v verdict is recorded" "$(logged bullet)" "usage-preflight $v"
done
for v in SKIPPED-BANK SKIPPED-FLEET UNEXPECTED; do
  reset; echo "$v" > "$STUB_LOG/verdict"; start "$work" "$doc" "$base" effort=high model=m
  check "R7 a $v verdict exits non-zero" "$(nonzero "$RC")" "nonzero"
  check "R7 a $v verdict writes no LIVE bullet" "$(logged bullet)" ""
  check "R7 a $v verdict releases the lock" "$(logged lock | tail -n 1)" "release $doc host-pid42"
  contains "R7 a $v verdict is named in the refusal" "$OUT" "$v"
done
reset; : > "$STUB_LOG/append-fails"; : > "$STUB_LOG/release-fails"; start "$work" "$doc" "$base" effort=high model=m
check "R7 a failing release exits non-zero" "$(nonzero "$RC")" "nonzero"
contains "R7 a failing release prints the token" "$OUT" "host-pid42"

reset; start "$work" "$doc" "$base" effort=high
check "R7 a wrong argument count exits 2" "$RC" "2"
reset; start "$work" "$doc" "$base" high m
check "R7 arguments without effort= and model= exit 2" "$RC" "2"
reset; start "$work" "$doc" no-such-ref effort=high model=m
check "R7 an unknown base sha exits non-zero" "$(nonzero "$RC")" "nonzero"
check "R7 an unknown base sha appends nothing" "$(logged bullet)" ""

ln -s "$tree" "$tmp/tree-link"
mkdir -p "$tmp/plain"
export GIT_CEILING_DIRECTORIES="$tmp"
for c in "$tree" "$tmp/tree-link" "$tmp/plain"; do
  reset; start "$c" "$doc" "$base" effort=high model=m
  check "R7 run from ${c##*/}: exit 2" "$RC" "2"
  check "R7 run from ${c##*/}: no lock taken" "$(logged lock)" ""
done
git -C "$tree" -c user.email=t@t -c user.name=t worktree add -q --detach "$tmp/linked" 2>/dev/null
reset; start "$tmp/linked" "$doc" "$(git -C "$tmp/linked" rev-parse HEAD)" effort=high model=m
check "R7 a linked worktree of the helper's repository is accepted" "$RC" "0"

printf '#!/usr/bin/env bash\nexec bash %q "$@"\n' "$HERE/queue-lock.sh" > "$tree/scripts/handover/queue-lock.sh"
printf '#!/usr/bin/env bash\nexec bash %q "$@"\n' "$HERE/chief-kit/append-results.sh" > "$tree/scripts/handover/chief-kit/append-results.sh"
hroot="$tmp/hroot"; mkdir -p "$hroot"
rdoc="$hroot/N1-doc.md"
printf '# doc\n\nRETASK token\n\n## Results\n' > "$rdoc"
reset
export HANDOVER_DIR="$hroot"
start "$work" "$rdoc" "$base" effort=high model=m
check "R7 real queue-lock and append-results: exit 0" "$RC" "0"
[ "$RC" -eq 0 ] || printf '%s\n' "$OUT"
check "R7 real siblings: one LIVE bullet" "$(grep -c -E '^- [0-9:]+ LIVE — started' "$rdoc")" "1"
# shellcheck disable=SC2016
tok="$(printf '%s\n' "$OUT" | sed -n 's/^release-token: `\(.*\)`$/\1/p')"
bash "$HERE/queue-lock.sh" release "$rdoc" "$tok" >/dev/null 2>&1
check "R7 real siblings: the printed token releases the lock" "$?" "0"
unset HANDOVER_DIR

proj="$tmp/projects/x-worktrees-y"; mkdir -p "$proj"
python3 - "$proj" "$tmp" <<'PY'
import json, sys
proj, tmp = sys.argv[1], sys.argv[2]
named = tmp + '/A-N1-doc.md'
unnamed = tmp + '/B-N2-doc.md'
open(named, 'w').write('run worker-start.sh\n\n## Results\n')
open(unnamed, 'w').write('old brief\n\n## Results\nworker-start.sh\n')

def row(kind, content, **extra):
    return dict({'type': kind, 'timestamp': '2026-12-10T10:00:00Z', 'message': content}, **extra)
def use(mid, tid, cmd):
    return row('assistant', {'id': mid, 'content': [{'type': 'tool_use', 'id': tid, 'name': 'Bash', 'input': {'command': cmd}}]})
def text(mid, **extra):
    return row('assistant', {'id': mid, 'content': [{'type': 'text', 'text': 'x'}]}, **extra)
def result(tid, out, err=False):
    return row('user', {'content': [{'type': 'tool_result', 'tool_use_id': tid, 'content': out, 'is_error': err}]})
def write(name, rows):
    with open('%s/%s.jsonl' % (proj, name), 'w') as f:
        for r in rows:
            f.write(json.dumps(r) + '\n')

helper = 'bash /r/scripts/handover/worker-start.sh %s abc effort=high model=m'
ok = 'release-token: `h-pid1`'
write('s1', [text('a'), use('b', 't1', helper % named), result('t1', ok)])
write('s2', [text('a'), text('a'), text('b'), text('side', isSidechain=True),
             use('c', 't1', 'bash /r/append-results.sh %s "LIVE x"' % unnamed), result('t1', 'ok')])
write('s3', [use('a', 't1', helper % named), result('t1', 'refused', True), text('b'), text('c'), text('d'),
             use('e', 't2', helper % named), result('t2', ok)])
write('s4', [use('a', 't1', helper % unnamed), result('t1', ok)])
PY
turns() { python3 "$HERE/worker-startup-turns.py" --projects "$tmp/projects" "$@" 2>&1; }
check "turns: both call forms, blocks counted once, a failed first call is not the end" \
  "$(turns 2026-12-01)" "sessions=4 median=2.5 p25=1.75 p75=3.5 failed-first-call=1"
check "turns: --brief-names-helper drops a doc that does not name the helper" \
  "$(turns 2026-12-01 --brief-names-helper)" "sessions=2 median=3.5 p25=2.75 p75=4.25 failed-first-call=1"
check "turns: --until excludes later sessions" "$(turns 2026-12-01 --until 2026-12-09)" "sessions=0 failed-first-call=0"

echo "---"
[ "$fails" -eq 0 ] && { echo "PASS - test-worker-start.sh"; exit 0; }
echo "$fails check(s) FAILED - test-worker-start.sh"
exit 1
