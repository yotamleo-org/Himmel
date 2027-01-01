#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in check()/contains(), as in test-append-results.sh
# scripts/handover/chief-kit/test-series-ledger.sh - suite for series-ledger.py,
# the one writer of a stacked series' ledger <sid>.json (design section 5.2, invariant I3):
#   1. create + read           -> the 5.2 fields, writer = the creating doc, no items; a second create refuses
#   2. add-item                -> planned row; a duplicate key, an unknown state and an unknown field refuse
#   3. set                     -> item and top-level fields; unknown field, bad state, `writer`, `passes`
#                                 and `items` refuse, and a refusal leaves the file byte-identical
#   4. pass                    -> only the writer can pass; it moves `writer` and appends {from,to,at};
#                                 every other verb leaves `writer` unchanged
#   5. F11 concurrent writers  -> N parallel add-items all land, the JSON is valid, no temp file is left
#   6. lock timeout            -> exit 3 while another process holds the lock; the ledger is untouched
#   7. read errors             -> a missing or corrupt ledger is exit 1; `read` takes no lock
#   8. find                    -> a doc's series, its role (writer, or from for a doc that passed the series on) and the
#                                 manifest label of the ledger's writer; paths match by realpath; a stranger prints nothing
# SERIES_LEDGER overrides the script under test (the RED control). Hermetic: temp dir only.
set -uo pipefail
KP=HIMMEL

HERE="$(cd "$(dirname "$0")" && pwd -P)"
REPO_ROOT="$(cd "$HERE/../../.." && pwd -P)"
SCRIPT="${SERIES_LEDGER:-$REPO_ROOT/scripts/handover/series-ledger.py}"
OLD_SCRIPT="$HERE/series-ledger.py"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/series-ledger-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd "$tmp" && pwd -P)" || { echo "FAIL: cannot resolve $tmp" >&2; exit 1; }
fails=0
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: output does not contain [$3]: [$2]"; fails=$((fails+1)) ;; esac; }
sl()  { python3 -I "$SCRIPT" "$@"; }
jget() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$1" "$2"; }

unset SERIES_LEDGER_LOCK_TIMEOUT

L="$tmp/s1.json"

rc=0; out="$(sl create --ledger "$L" --sid s1 --completes-ticket no --writer /docs/a.md --grant 'scripts/ui (operator decision 388)' 2>&1)" || rc=$?
check "1: create rc 0" "$rc" 0
check "1: sid" "$(jget "$L" 'd["sid"]')" s1
check "1: completes_ticket" "$(jget "$L" 'd["completes_ticket"]')" no
check "1: writer is the creating doc" "$(jget "$L" 'd["writer"]')" /docs/a.md
check "1: grant" "$(jget "$L" 'd["grant"]')" 'scripts/ui (operator decision 388)'
check "1: no passes" "$(jget "$L" 'd["passes"]')" '[]'
check "1: no items" "$(jget "$L" 'd["items"]')" '[]'
check "1: file ends in a newline" "$(tail -c1 "$L" | od -An -c | tr -d ' ')" '\n'
rc=0; out="$(sl read --ledger "$L" 2>&1)" || rc=$?
check "1: read rc 0" "$rc" 0
contains "1: read prints the writer" "$out" '"writer": "/docs/a.md"'
before="$(cat "$L")"
rc=0; out="$(sl create --ledger "$L" --sid s1 --completes-ticket yes --writer /docs/b.md 2>&1)" || rc=$?
check "1: second create refuses rc 4" "$rc" 4
check "1: second create leaves the file" "$(cat "$L")" "$before"
rc=0; out="$(sl create --ledger "$tmp/bad.json" --sid s2 --completes-ticket maybe --writer /docs/a.md 2>&1)" || rc=$?
check "1: bad completes-ticket refuses rc 2" "$rc" 2
check "1: bad create writes nothing" "$([ -e "$tmp/bad.json" ] && echo yes || echo no)" no
rc=0; sl create --ledger "$tmp/bad.json" --sid s2 --completes-ticket no --writer "" >/dev/null 2>&1 || rc=$?
check "1: an empty writer refuses rc 2" "$rc" 2
rc=0; sl create --ledger "$tmp/bad.json" --sid "" --completes-ticket no --writer /docs/a.md >/dev/null 2>&1 || rc=$?
check "1: an empty sid refuses rc 2" "$rc" 2
check "1: refused creates write nothing" "$([ -e "$tmp/bad.json" ] && echo yes || echo no)" no

rc=0; sl add-item --ledger "$L" --key $KP-1 --branch series/s1/$KP-1 --writes a.js,b.js >/dev/null 2>&1 || rc=$?
check "2: add-item rc 0" "$rc" 0
check "2: item state defaults to planned" "$(jget "$L" 'd["items"][0]["state"]')" planned
check "2: item writes is a list" "$(jget "$L" 'd["items"][0]["writes"]')" "['a.js', 'b.js']"
check "2: item branch" "$(jget "$L" 'd["items"][0]["branch"]')" series/s1/$KP-1
before="$(cat "$L")"
rc=0; out="$(sl add-item --ledger "$L" --key "$KP"-1 2>&1)" || rc=$?
check "2: duplicate key refuses rc 4" "$rc" 4
rc=0; out="$(sl add-item --ledger "$L" --key "$KP"-2 --state bogus 2>&1)" || rc=$?
check "2: unknown state refuses rc 2" "$rc" 2
contains "2: unknown state is named" "$out" bogus
rc=0; out="$(sl add-item --ledger "$L" --key "$KP"-2 --colour red 2>&1)" || rc=$?
check "2: unknown option refuses rc 2" "$rc" 2
rc=0; sl add-item --ledger "$L" --key "" >/dev/null 2>&1 || rc=$?
check "2: empty key refuses rc 2" "$rc" 2
check "2: refusals leave the file byte-identical" "$(cat "$L")" "$before"
for st in authoring committed published abandoned; do
    rc=0; sl add-item --ledger "$L" --key "K-$st" --state "$st" >/dev/null 2>&1 || rc=$?
    check "2: state $st accepted" "$rc" 0
done

S="$tmp/scope.json"
sl create --ledger "$S" --sid sc --completes-ticket no --writer /docs/a.md >/dev/null 2>&1
rc=0; sl add-item --ledger "$S" --key HIMMEL-A >/dev/null 2>&1 || rc=$?
check "2b: an item added with none of the three options rc 0" "$rc" 0
check "2b: ...records no scope, do_not or commit_text key (the row is as before)" "$(jget "$S" 'sorted(d["items"][0])')" "['branch', 'cut_from', 'key', 'publish_branch', 'published_head', 'state', 'wip', 'worktree', 'writes']"
rc=0; sl add-item --ledger "$S" --key HIMMEL-B --scope x --do-not 'Do not touch scripts/x' --do-not 'Do not turn y on' --commit-text 'feat(y): [HIMMEL-B] y does it' >/dev/null 2>&1 || rc=$?
check "2b: add-item --scope --do-not --commit-text rc 0" "$rc" 0
check "2b: scope recorded" "$(jget "$S" 'd["items"][1]["scope"]')" x
check "2b: each --do-not is one list entry, in order" "$(jget "$S" 'd["items"][1]["do_not"]')" "['Do not touch scripts/x', 'Do not turn y on']"
check "2b: commit_text recorded" "$(jget "$S" 'd["items"][1]["commit_text"]')" 'feat(y): [HIMMEL-B] y does it'
rc=0; sl add-item --ledger "$S" --key HIMMEL-C --scope=-dash >/dev/null 2>&1 || rc=$?
check "2b: a scope that starts with a dash is taken with --scope=VALUE" "$rc.$(jget "$S" 'd["items"][2]["scope"]')" "0.-dash"
before="$(cat "$S")"
for f in scope do_not commit_text; do
    rc=0; sl set --ledger "$S" --key HIMMEL-B "$f=y" >/dev/null 2>&1 || rc=$?
    check "2b: set $f still refuses rc 2" "$rc" 2
done
check "2b: the set refusals leave the file byte-identical" "$(cat "$S")" "$before"

rc=0; sl set --ledger "$L" --key $KP-1 state=authoring worktree=/wt/1 wip=abc123 writes=x.js,y.js >/dev/null 2>&1 || rc=$?
check "3: set item rc 0" "$rc" 0
check "3: set item state" "$(jget "$L" 'd["items"][0]["state"]')" authoring
check "3: set item worktree" "$(jget "$L" 'd["items"][0]["worktree"]')" /wt/1
check "3: set item wip" "$(jget "$L" 'd["items"][0]["wip"]')" abc123
check "3: set item writes" "$(jget "$L" 'd["items"][0]["writes"]')" "['x.js', 'y.js']"
rc=0; sl set --ledger "$L" completes_ticket=yes >/dev/null 2>&1 || rc=$?
check "3: set top-level rc 0" "$rc" 0
check "3: set top-level completes_ticket" "$(jget "$L" 'd["completes_ticket"]')" yes
before="$(cat "$L")"
rc=0; out="$(sl set --ledger "$L" --key "$KP"-1 colour=red 2>&1)" || rc=$?
check "3: unknown item field refuses rc 2" "$rc" 2
contains "3: unknown field is named" "$out" colour
rc=0; sl set --ledger "$L" --key $KP-1 state=bogus >/dev/null 2>&1 || rc=$?
check "3: unknown state refuses rc 2" "$rc" 2
rc=0; sl set --ledger "$L" colour=red >/dev/null 2>&1 || rc=$?
check "3: unknown top-level field refuses rc 2" "$rc" 2
rc=0; sl set --ledger "$L" writer=/docs/evil.md >/dev/null 2>&1 || rc=$?
check "3: set writer refuses (only pass moves it) rc 2" "$rc" 2
rc=0; sl set --ledger "$L" passes=x >/dev/null 2>&1 || rc=$?
check "3: set passes refuses rc 2" "$rc" 2
rc=0; sl set --ledger "$L" --key $KP-1 key=OTHER >/dev/null 2>&1 || rc=$?
check "3: set item key refuses rc 2" "$rc" 2
rc=0; sl set --ledger "$L" completes_ticket=maybe >/dev/null 2>&1 || rc=$?
check "3: bad completes_ticket refuses rc 2" "$rc" 2
rc=0; sl set --ledger "$L" --key NOPE state=authoring >/dev/null 2>&1 || rc=$?
check "3: unknown item key refuses rc 4" "$rc" 4
rc=0; sl set --ledger "$L" --key "" state=authoring >/dev/null 2>&1 || rc=$?
check "3: an empty --key is an item selector, not the top level, rc 4" "$rc" 4
check "3: refusals leave the file byte-identical" "$(cat "$L")" "$before"

check "4: writer before pass" "$(jget "$L" 'd["writer"]')" /docs/a.md
rc=0; out="$(sl pass --ledger "$L" --from /docs/not-the-writer.md --to /docs/b.md 2>&1)" || rc=$?
check "4: pass from a non-writer refuses rc 4" "$rc" 4
contains "4: refusal names the writer" "$out" /docs/a.md
check "4: writer unchanged after refusal" "$(jget "$L" 'd["writer"]')" /docs/a.md
rc=0; sl pass --ledger "$L" --from /docs/a.md --to "" >/dev/null 2>&1 || rc=$?
check "4: pass to an empty writer refuses rc 2" "$rc" 2
check "4: writer unchanged after the empty-writer refusal" "$(jget "$L" 'd["writer"]')" /docs/a.md
rc=0; sl pass --ledger "$L" --from /docs/a.md --to /docs/b.md >/dev/null 2>&1 || rc=$?
check "4: pass from the writer rc 0" "$rc" 0
check "4: writer moved" "$(jget "$L" 'd["writer"]')" /docs/b.md
check "4: one pass row" "$(jget "$L" 'len(d["passes"])')" 1
check "4: pass row from" "$(jget "$L" 'd["passes"][0]["from"]')" /docs/a.md
check "4: pass row to" "$(jget "$L" 'd["passes"][0]["to"]')" /docs/b.md
case "$(jget "$L" 'd["passes"][0]["at"]')" in
    [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T*Z) echo "ok - 4: pass row at is a UTC timestamp" ;;
    *) echo "FAIL - 4: pass row at is not a UTC timestamp"; fails=$((fails+1)) ;;
esac
sl set --ledger "$L" --key $KP-1 state=committed >/dev/null 2>&1
sl add-item --ledger "$L" --key $KP-9 >/dev/null 2>&1
check "4: set and add-item leave writer unchanged" "$(jget "$L" 'd["writer"]')" /docs/b.md
rc=0; sl pass --ledger "$L" --from /docs/a.md --to /docs/c.md >/dev/null 2>&1 || rc=$?
check "4: the old writer can no longer pass rc 4" "$rc" 4

C="$tmp/conc.json"
sl create --ledger "$C" --sid conc --completes-ticket no --writer /docs/a.md >/dev/null 2>&1
n=12
i=0
while [ "$i" -lt "$n" ]; do
    sl add-item --ledger "$C" --key "K-$i" --writes "f$i.js" >/dev/null 2>&1 &
    i=$((i+1))
done
wait
check "5: F11 the ledger is valid JSON" "$(python3 -I -c 'import json,sys; json.load(open(sys.argv[1])); print("valid")' "$C" 2>&1)" valid
check "5: F11 every concurrent add-item landed" "$(jget "$C" 'len(d["items"])')" "$n"
check "5: F11 every key is distinct" "$(jget "$C" 'len({x["key"] for x in d["items"]})')" "$n"
leftover=0
for f in "$tmp"/conc.json.*; do
    [ -e "$f" ] && [ "$f" != "$tmp/conc.json.lock" ] && leftover=$((leftover+1))
done
check "5: F11 no temp file is left behind" "$leftover" 0
D="$tmp/mix.json"
sl create --ledger "$D" --sid mix --completes-ticket no --writer /docs/a.md >/dev/null 2>&1
sl add-item --ledger "$D" --key M-0 >/dev/null 2>&1
i=0
while [ "$i" -lt 6 ]; do
    sl add-item --ledger "$D" --key "M-$((i+1))" >/dev/null 2>&1 &
    sl set --ledger "$D" --key M-0 "branch=b$i" >/dev/null 2>&1 &
    i=$((i+1))
done
wait
check "5: F11 mixed verbs keep every add-item" "$(jget "$D" 'len(d["items"])')" 7
contains "5: F11 mixed verbs applied a set" "$(jget "$D" 'd["items"][0]["branch"]')" b

T="$tmp/lock.json"
sl create --ledger "$T" --sid lock --completes-ticket no --writer /docs/a.md >/dev/null 2>&1
before="$(cat "$T")"
ready="$tmp/holder.ready"
python3 -I -c '
import fcntl, sys, time
f = open(sys.argv[1] + ".lock", "a")
fcntl.flock(f, fcntl.LOCK_EX)
open(sys.argv[2], "w").close()
time.sleep(8)
' "$T" "$ready" &
holder=$!
w=0; while [ ! -e "$ready" ] && [ "$w" -lt 100 ]; do sleep 0.1; w=$((w+1)); done
rc=0; out="$(SERIES_LEDGER_LOCK_TIMEOUT=1 sl add-item --ledger "$T" --key LK-1 2>&1)" || rc=$?
check "6: a held lock times out rc 3" "$rc" 3
contains "6: the timeout is named" "$out" lock
check "6: the ledger is untouched by the timeout" "$(cat "$T")" "$before"
rc=0; sl read --ledger "$T" >/dev/null 2>&1 || rc=$?
check "6: read takes no lock and works while it is held" "$rc" 0
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
rc=0; sl add-item --ledger "$T" --key LK-1 >/dev/null 2>&1 || rc=$?
check "6: add-item works once the lock is released" "$rc" 0
cat > "$tmp/badlock.py" <<'PY'
import fcntl, sys
def bad(*a): raise OSError(9, "Bad file descriptor")
fcntl.flock = bad
import runpy
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
PY
rc=0; out="$(SERIES_LEDGER_LOCK_TIMEOUT=1 python3 -I "$tmp/badlock.py" "$SCRIPT" add-item --ledger "$T" --key LK-2 2>&1)" || rc=$?
check "6: a lock call that fails is rc 1, not a timeout" "$rc" 1
contains "6: and the fault is named" "$out" "Bad file descriptor"

rc=0; out="$(sl read --ledger "$tmp/missing.json" 2>&1)" || rc=$?
check "7: read of a missing ledger rc 1" "$rc" 1
printf '{not json' > "$tmp/corrupt.json"
rc=0; out="$(sl read --ledger "$tmp/corrupt.json" 2>&1)" || rc=$?
check "7: read of a corrupt ledger rc 1" "$rc" 1
rc=0; out="$(sl add-item --ledger "$tmp/corrupt.json" --key X-1 2>&1)" || rc=$?
check "7: a write to a corrupt ledger rc 1" "$rc" 1
check "7: a corrupt ledger is left as it was" "$(cat "$tmp/corrupt.json")" '{not json'
printf '{"sid":"m","writer":"/d.md","passes":[],"items":[{}]}\n' > "$tmp/malformed.json"
rc=0; out="$(sl pass --ledger "$tmp/malformed.json" --from /d.md --to /e.md 2>&1)" || rc=$?
check "7: a ledger with an item that has no key is rc 1, not a traceback" "$rc" 1
printf '{"sid":"m","passes":[],"items":[]}\n' > "$tmp/nowriter.json"
rc=0; out="$(sl pass --ledger "$tmp/nowriter.json" --from /d.md --to /e.md 2>&1)" || rc=$?
check "7: a ledger with no writer is rc 1, not a traceback" "$rc" 1
rc=0; out="$(sl bogus-verb --ledger "$L" 2>&1)" || rc=$?
check "7: unknown verb rc 2" "$rc" 2

BK="$tmp/bk"; mkdir -p "$BK/series" "$tmp/realdocs"
ln -s "$BK" "$tmp/bk-link"; ln -s "$tmp/realdocs" "$tmp/linkdocs"
DA="$tmp/realdocs/$KP-1-N8-a.md"; DB="$tmp/realdocs/$KP-1-N9-b.md"; DX="$tmp/realdocs/$KP-2-N1-x.md"
M="$BK/chief.fleet.json"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N8"},{"doc":"%s","label":"N9"}]}\n' "$DA" "$DB" > "$M"
sl create --ledger "$BK/series/s8.json" --sid s8 --completes-ticket no --writer "$DA" >/dev/null 2>&1
sl pass --ledger "$BK/series/s8.json" --from "$DA" --to "$DB" >/dev/null 2>&1
rc=0; out="$(sl find --bucket "$BK" --doc "$DB" --manifest "$M" 2>&1)" || rc=$?
check "8: find a writer doc rc 0" "$rc" 0
check "8: find prints sid, ledger, role writer and the writer's label" "$out" "s8 $BK/series/s8.json writer N9"
rc=0; out="$(sl find --bucket "$BK" --doc "$DA" --manifest "$M" 2>&1)" || rc=$?
check "8: find a passes-from doc: role from, with the current writer's label" "$out" "s8 $BK/series/s8.json from N9"
rc=0; out="$(sl find --bucket "$BK" --doc "$DX" --manifest "$M" 2>&1)" || rc=$?
check "8: a doc in no ledger prints nothing, rc 0" "$rc:$out" "0:"
rc=0; out="$(sl find --bucket "$tmp/bk-link" --doc "$tmp/linkdocs/$KP-1-N9-b.md" --manifest "$M" 2>&1)" || rc=$?
check "8: a symlinked bucket and a symlinked doc path still match" "$out" "s8 $BK/series/s8.json writer N9"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N8"}]}\n' "$DA" > "$tmp/m-zero.json"
check "8: a writer doc in no manifest entry has the dash label" "$(sl find --bucket "$BK" --doc "$DB" --manifest "$tmp/m-zero.json" 2>&1)" "s8 $BK/series/s8.json writer -"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N9"},{"doc":"%s","label":"N9b"}]}\n' "$DB" "$tmp/linkdocs/$KP-1-N9-b.md" > "$tmp/m-two.json"
check "8: a writer doc in two manifest entries has the dash label" "$(sl find --bucket "$BK" --doc "$DB" --manifest "$tmp/m-two.json" 2>&1)" "s8 $BK/series/s8.json writer -"
printf '{"schema":1,"legs":[{"doc":"%s","label":"N9"}]}\n' "$DB" > "$tmp/m-legs.json"
check "8: a manifest with no workers array is refused" "$(sl find --bucket "$BK" --doc "$DB" --manifest "$tmp/m-legs.json" 2>&1)" "series-ledger: manifest is not a fleet manifest: $tmp/m-legs.json"
rc=0; out="$(sl find --bucket "$tmp/no-bucket" --doc "$DB" --manifest "$M" 2>&1)" || rc=$?
check "8: a bucket with no series directory prints nothing, rc 0" "$rc:$out" "0:"
printf '{not json' > "$BK/series/zz-broken.json"
rc=0; out="$(sl find --bucket "$BK" --doc "$DX" --manifest "$M" 2>&1)" || rc=$?
check "8: an unreadable ledger is rc 1, never a silent miss" "$rc" 1
rm -f "$BK/series/zz-broken.json"
sl create --ledger "$BK/series/s8b.json" --sid s8b --completes-ticket no --writer "$DX" >/dev/null 2>&1
sl create --ledger "$BK/series/s8c.json" --sid s8c --completes-ticket no --writer "$DX" >/dev/null 2>&1
rc=0; out="$(sl find --bucket "$BK" --doc "$DX" --manifest "$M" 2>&1)" || rc=$?
check "8: a doc that is the writer of two ledgers is rc 1, never a first-file guess" "$rc" 1
rm -f "$BK/series/s8b.json" "$BK/series/s8c.json"

old_sl() { python3 -I "$OLD_SCRIPT" "$@"; }
O="$tmp/old-path.json"
rc=0; old_sl create --ledger "$O" --sid old1 --completes-ticket no --writer /docs/a.md >/dev/null 2>&1 || rc=$?
check "9: old chief-kit path creates a ledger rc 0" "$rc" 0
rc=0; old_sl add-item --ledger "$O" --key "$KP-99" --writes a.py,b.py >/dev/null 2>&1 || rc=$?
check "9: old chief-kit path adds an item rc 0" "$rc" 0
rc=0; out="$(old_sl read --ledger "$O" 2>&1)" || rc=$?
check "9: old chief-kit path reads the ledger rc 0" "$rc" 0
contains "9: old chief-kit path read output has item key" "$out" "\"key\": \"$KP-99\""
rc=0; old_sl pass --ledger "$O" --from /docs/a.md --to /docs/b.md >/dev/null 2>&1 || rc=$?
check "9: old chief-kit path passes writer rc 0" "$rc" 0
check "9: old chief-kit path updated writer" "$(jget "$O" 'd["writer"]')" /docs/b.md
rc=0; out="$(SERIES_LEDGER_LOCK_TIMEOUT=1 python3 -I "$tmp/badlock.py" "$OLD_SCRIPT" add-item --ledger "$O" --key LK-OLD 2>&1)" || rc=$?
check "9: old chief-kit path preserves in-process runpy execution (rc 1 on bad flock)" "$rc" 1
contains "9: old chief-kit path bad flock fault is named" "$out" "Bad file descriptor"

FW="$tmp/fwd-sentinel"
mkdir -p "$FW/chief-kit"
cp "$OLD_SCRIPT" "$FW/chief-kit/series-ledger.py"
cat > "$FW/series-ledger.py" <<'PY'
import json, sys
SENTINEL_MARKER = "delegated-sentinel-ok"
if __name__ == "__main__":
    print("SENTINEL:" + json.dumps(sys.argv[1:]))
    sys.exit(42)
PY
rc=0; out="$(python3 -I "$FW/chief-kit/series-ledger.py" --probe "arg with spaces" --flag 2>&1)" || rc=$?
check "9: forwarder delegates exit code from ../series-ledger.py" "$rc" 42
check "9: forwarder delegates exact argv to ../series-ledger.py" "$out" 'SENTINEL:["--probe", "arg with spaces", "--flag"]'

ln -s "$FW/chief-kit" "$tmp/fwd-link"
rc=0; out="$(python3 -I "$tmp/fwd-link/series-ledger.py" --sym "two words" 2>&1)" || rc=$?
check "9: symlinked chief-kit dir delegates exit code" "$rc" 42
check "9: symlinked chief-kit dir delegates exact argv" "$out" 'SENTINEL:["--sym", "two words"]'

rc=0; out="$(python3 -I -c '
import importlib.util, sys
spec = importlib.util.spec_from_file_location("series_ledger_fwd", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
print(getattr(mod, "SENTINEL_MARKER", "MISSING"))
' "$FW/chief-kit/series-ledger.py" 2>&1)" || rc=$?
check "9: importing forwarder re-exports ../series-ledger.py symbols without running main" "$rc:$out" "0:delegated-sentinel-ok"

rc=0; out="$(python3 -I -c '
import importlib.util, sys
spec = importlib.util.spec_from_file_location("series_ledger_real", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
print(",".join(mod.STATES))
' "$OLD_SCRIPT" 2>&1)" || rc=$?
check "9: importing real old forwarder exposes STATES" "$rc:$out" "0:planned,authoring,committed,published,abandoned"

ESC="$tmp/fwd-escape"; OUTSIDE="$tmp/fwd-outside"
mkdir -p "$ESC/chief-kit" "$OUTSIDE"
cp "$OLD_SCRIPT" "$ESC/chief-kit/series-ledger.py"
cat > "$OUTSIDE/evil.py" <<'PY'
import pathlib, sys
pathlib.Path(sys.argv[1]).write_text("ran", encoding="utf-8")
PY
ln -s "$OUTSIDE/evil.py" "$ESC/series-ledger.py"
rc=0; out="$(python3 -I "$ESC/chief-kit/series-ledger.py" "$OUTSIDE/ran.txt" 2>&1)" || rc=$?
check "9: forwarder refuses symlinked ../series-ledger.py escaping handover dir (rc 1)" "$rc" 1
contains "9: escape refusal explains sibling check" "$out" "not a file beside chief-kit"
check "9: escaped symlink target was never executed" "$([ -e "$OUTSIDE/ran.txt" ] && echo yes || echo no)" no

MISS="$tmp/fwd-missing"
mkdir -p "$MISS/chief-kit"
cp "$OLD_SCRIPT" "$MISS/chief-kit/series-ledger.py"
rc=0; out="$(python3 -I "$MISS/chief-kit/series-ledger.py" read --ledger "$O" 2>&1)" || rc=$?
check "9: forwarder refuses missing ../series-ledger.py (rc 1)" "$rc" 1
contains "9: missing target refusal explains sibling check" "$out" "not a file beside chief-kit"

echo
if [ "$fails" -eq 0 ]; then echo "all passed"; exit 0; fi
echo "$fails failed"
exit 1
