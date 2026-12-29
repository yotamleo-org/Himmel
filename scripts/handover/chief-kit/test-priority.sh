#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in the pass/fail reporting lines, as in test-next-dispatchable.sh
# test-priority.sh — Exercises priority.sh (path, show, propose, apply) and fill_order.py on a fixture state repo, a
# fixture Jira mirror (HOLDS_MIRROR) and fixture candidates: no real record, mirror or state repo is touched.
# PRIORITY_SH overrides the script under test (the RED control: a stub that exits 2 fails every row on its own assertion).
# bash 3.2-safe.
#
# Run: bash scripts/handover/chief-kit/test-priority.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${PRIORITY_SH:-$HERE/priority.sh}"
REPO_ROOT="$(cd "$HERE/../../.." && pwd)"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi
}
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3' in: $2)" ;; esac; }
lacks() { case "$2" in *"$3"*) fail "$1 (found '$3' in: $2)" ;; *) pass "$1" ;; esac; }

# shellcheck source=../../lib/himmel-tmp.sh
. "$REPO_ROOT/scripts/lib/himmel-tmp.sh"
TMP_ROOT="$(himmel_tmp_root)" && mkdir -p "$TMP_ROOT" || exit 1
WORK="$(mktemp -d "$TMP_ROOT/priority-test.XXXXXX")" || exit 1
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home" HANDOVER_DIR="$WORK/h" USER_SLUG=tester HOLDS_MIRROR="$WORK/mirror"
mkdir -p "$HOME" "$HANDOVER_DIR" "$HOLDS_MIRROR"
unset HIMMEL_FILL_ORDER

mkkey() {
    printf -- '---\nkey: "ACME-%s"\nstatus: "%s"\nstatusCategory: "%s"\n---\n\n# ACME-%s: %s\n' "$1" "$2" "$2" "$1" "$3" > "$HOLDS_MIRROR/ACME-$1.md"
}
mkkey 1 Done "title one"
for n in 2 3 4 5 6 7 8; do mkkey "$n" "To Do" "title $n"; done

SR="$WORK/state"
git init -q -b main "$SR" || { echo "FAIL: could not build the fixture state repo"; exit 1; }
git -C "$SR" config user.name t; git -C "$SR" config user.email t@example.com
git -C "$SR" config commit.gpgsign false; git -C "$SR" config core.hooksPath /dev/null
REC="$SR/specs/priority/fill-order.jsonl"
export HIMMEL_FILL_ORDER="$REC"

printf 'cost first, then the rest\n' > "$WORK/words.txt"
printf 'yes, go\n' > "$WORK/yes.txt"
: > "$WORK/empty.txt"
cand() { printf '%s\n' "$2" > "$WORK/$1.json"; }
OV='{"kind":"emergency","title":"Stop the burn","opened":"2026-12-02","buckets":[{"id":"a","title":"Cuts","waves":[["ACME-1","ACME-2","ACME-3"],["ACME-4"]]},{"id":"h","title":"Held","hold":"operator","waves":[["ACME-5"]]}]}'
cand c1 "{\"plan\":{\"buckets\":[{\"id\":\"p\",\"title\":\"Plan\",\"waves\":[[\"ACME-6\"]]}]},\"overlay\":$OV}"
cand c2 "{\"plan\":{\"buckets\":[{\"id\":\"p\",\"title\":\"Plan\",\"waves\":[[\"ACME-6\",\"ACME-7\"]]}]},\"overlay\":$OV}"
cand c2e "{\"plan\":{\"buckets\":[{\"id\":\"p\",\"title\":\"Plan edited\",\"waves\":[[\"ACME-6\",\"ACME-7\"]]}]},\"overlay\":$OV}"
cand c3 '{"plan":{"buckets":[{"id":"a","title":"A","waves":[["ACME-1"]]},{"id":"b","title":"B","waves":[["ACME-2"]]},{"id":"h","title":"Held","hold":["bucket:a","bucket:b"],"waves":[["ACME-3"]]}]},"overlay":null}'
cand cend '{"plan":{"buckets":[{"id":"p","title":"Plan","waves":[["ACME-6","ACME-7","ACME-3"]]}]},"overlay":null}'

propose() { bash "$SUT" propose --from "$WORK/$1.json" 2>"$WORK/propose.err"; }
code_of() { propose "$1" | sed -n 's/^confirm=//p' | head -n 1; }
apply() {
    local c="$1" code="$2" d="$3"; shift 3
    bash "$SUT" apply --from "$WORK/$c.json" --confirm "$code" --words-file "$WORK/words.txt" --yes-file "$WORK/yes.txt" --decision "$d" "$@" >"$WORK/apply.out" 2>"$WORK/apply.err"
}
nlines() { if [ -f "${1:-$REC}" ]; then grep -c . "${1:-$REC}"; else echo 0; fi; }
jline() {
    python3 -I - "${3:-$REC}" "$1" "$2" <<'PYEOF'
import json, sys
try:
    rows = [l for l in open(sys.argv[1], encoding='utf-8').read().split('\n') if l]
    print(json.loads(rows[int(sys.argv[2]) - 1])[sys.argv[3]])
except (OSError, IndexError):
    print('<no such line>')
PYEOF
}
sha_line() { python3 -I - "${2:-$REC}" "$1" <<'PYEOF'
import hashlib, sys
try:
    rows = [l for l in open(sys.argv[1], encoding='utf-8').read().split('\n') if l]
    print(hashlib.sha256(rows[int(sys.argv[2]) - 1].encode()).hexdigest())
except (OSError, IndexError):
    print('<no such line to hash>')
PYEOF
}

check "path: HIMMEL_FILL_ORDER names the record" "/x/y.jsonl" "$(HIMMEL_FILL_ORDER=/x/y.jsonl bash "$SUT" path)"
check "path: with no override it is built from the handover root and the user slug" "$WORK/h/tester/himmel/specs/priority/fill-order.jsonl" "$(env -u HIMMEL_FILL_ORDER bash "$SUT" path)"
nv="$(bash "$SUT" nonsense 2>&1)"; check "an unknown verb is a usage error (rc 2)" "2" "$?"
has "an unknown verb is named in the usage text" "$nv" "usage: priority.sh"

absent="$(bash "$SUT" show 2>&1)"; check "show: an absent record exits 0" "0" "$?"
has "show: an absent record says so" "$absent" "no fill-order record at $REC"
check "show --line: an absent record prints nothing" "" "$(bash "$SUT" show --line)"
echo '[]' > "$WORK/no-tickets.json"
none="$(bash "$SUT" export-json 2>&1)"; check "export-json: an absent record exits 0" "0" "$?"
check "export-json: an absent record is an empty order, the same as the parser's own" "$(bash "$SUT" export-json --tickets-json "$WORK/no-tickets.json")" "$none"
has "export-json: an absent record is called absent" "$none" '"state": "absent"'
noroot="$(env -u HIMMEL_FILL_ORDER HANDOVER_DIR="$WORK/no-such-root" bash "$SUT" export-json 2>/dev/null)"; check "export-json: no handover root exits 0" "0" "$?"
check "export-json: no handover root is an empty order too" "$none" "$noroot"
env -u HIMMEL_FILL_ORDER HANDOVER_DIR="$WORK/no-such-root" bash "$SUT" show >/dev/null 2>&1; check "show: no handover root stays a usage error (rc 2)" "2" "$?"

out1="$(propose c1)"; check "propose: a valid candidate exits 0 against an absent record" "0" "$?"
code1="$(printf '%s\n' "$out1" | sed -n 's/^confirm=//p')"
printf '%s' "$code1" | grep -qE '^[0-9a-f]{12}$' && pass "propose: the code is 12 hex" || fail "propose: the code is 12 hex (got '$code1')"
check "propose: writes nothing" "no" "$([ -e "$REC" ] && echo yes || echo no)"
has "propose: the read-back names the overlay" "$out1" 'overlay: emergency "Stop the burn"'
has "propose: the read-back names a held bucket and its wake" "$out1" "held (waits on operator)"
has "propose: --keys text carries a mirror title" "$out1" "ACME-2 title 2"
apply c1 "$code1" 1901; check "apply-genesis: exits 0" "0" "$?"
check "apply-genesis: one line landed" "1" "$(nlines)"
check "apply-genesis: rev 1" "1" "$(jline 1 rev)"
check "apply-genesis: prev is empty" "" "$(jline 1 prev)"
check "apply-genesis: the commit is taken and the tree is clean after it" "1:" "$(git -C "$SR" rev-list --count HEAD 2>/dev/null):$(git -C "$SR" status --porcelain)"
check "apply-genesis: the record is the committed file" "specs/priority/fill-order.jsonl" "$(git -C "$SR" show --name-only --format= HEAD)"

printf '# chief\n\n## Live state\n\nworkers: none\n\n## Results\n' > "$WORK/doc.md"
code2="$(code_of c2)"
apply c2 "$code2" 1902 --doc "$WORK/doc.md" --by "chief-x"; check "apply-ok: exits 0" "0" "$?"
check "apply-ok: two lines" "2" "$(nlines)"
check "apply-ok: rev 2" "2" "$(jline 2 rev)"
check "apply-ok: prev is the sha256 of line 1" "$(sha_line 1)" "$(jline 2 prev)"
check "apply-ok: the words are verbatim" "cost first, then the rest" "$(jline 2 words)"
check "apply-ok: the yes is verbatim" "yes, go" "$(jline 2 yes)"
check "apply-ok: the decision is kept" "1902" "$(jline 2 decision)"
check "apply-ok: by is kept" "chief-x" "$(jline 2 by)"
check "apply-ok: committed" "2" "$(git -C "$SR" rev-list --count HEAD)"
check "apply-ok: the doc carries the fill-order line once, inside Live state" "fill-order: $REC r2" "$(sed -n '/^## Live state/,/^## Results/p' "$WORK/doc.md" | grep '^fill-order:')"
code2b="$(code_of c2e)"; apply c2e "$code2b" 1903 --doc "$WORK/doc.md"
check "apply-ok: a second apply replaces the doc line" "1:fill-order: $REC r3" "$(grep -c '^fill-order:' "$WORK/doc.md"):$(grep '^fill-order:' "$WORK/doc.md")"

stale_code="$(code_of c2)"
code_x="$(code_of c3)"; apply c3 "$code_x" 1904
check "apply-stale: the in-between apply landed" "4" "$(nlines)"
apply c2 "$stale_code" 1905; check "apply-stale: a code from before the newest revision exits 3" "3" "$?"
check "apply-stale: nothing was appended" "4" "$(nlines)"
edit_code="$(code_of c2)"
apply c2e "$edit_code" 1906; check "apply-edited: an edited candidate exits 3" "3" "$?"
check "apply-edited: nothing was appended" "4" "$(nlines)"

n0="$(nlines)"; okc="$(code_of c2)"
nw() {
    local name="$1" needle="$2" err; shift 2
    err="$(bash "$SUT" apply --from "$WORK/c2.json" --confirm "$okc" "$@" 2>&1 >/dev/null)"; check "apply-no-words: $name is refused (rc 2)" "2" "$?"
    has "apply-no-words: $name names the reason" "$err" "$needle"
}
nw "no words file" "--words-file" --yes-file "$WORK/yes.txt" --decision 1907
nw "no yes file" "--yes-file" --words-file "$WORK/words.txt" --decision 1907
nw "no decision" "--decision" --words-file "$WORK/words.txt" --yes-file "$WORK/yes.txt"
nw "an empty words file" "empty" --words-file "$WORK/empty.txt" --yes-file "$WORK/yes.txt" --decision 1907
nw "an empty yes file" "empty" --words-file "$WORK/words.txt" --yes-file "$WORK/empty.txt" --decision 1907
nw "an empty --by" "--by" --words-file "$WORK/words.txt" --yes-file "$WORK/yes.txt" --decision 1907 --by ""
nw "a decision that is no number" "--decision" --words-file "$WORK/words.txt" --yes-file "$WORK/yes.txt" --decision seven
check "apply-no-words: nothing was appended" "$n0" "$(nlines)"

inv() {
    cand inv "$2"
    bash "$SUT" propose --from "$WORK/inv.json" > "$WORK/inv.out" 2> "$WORK/inv.err"; check "invalid-candidate: $1 exits 1" "1" "$?"
    [ -z "${3:-}" ] || has "invalid-candidate: $1 is named" "$(cat "$WORK/inv.err")" "$3"
    lacks "invalid-candidate: $1 raises no traceback" "$(cat "$WORK/inv.err")" "Traceback"
}
B() { printf '{"id":"%s","title":"%s","waves":%s%s}' "$1" "$1" "$2" "${3:+,$3}"; }
wv() { local out="" k; for k in "$@"; do out="$out${out:+,}\"$k\""; done; printf '[[%s]]' "$out"; }
K2=ACME-2; K3=ACME-3; K4=ACME-4; K999=ACME-999
P() { printf '{"plan":{"buckets":[%s]},"overlay":null}' "$1"; }
inv "a duplicate key" "$(P "$(B a "$(wv "$K2" "$K2")")")" "duplicate key $K2"
inv "a key in two buckets" "$(P "$(B a "$(wv "$K2")"),$(B b "$(wv "$K2")")")"
inv "a duplicate bucket id across the levels" "{\"plan\":{\"buckets\":[$(B a "$(wv "$K2")")]},\"overlay\":{\"kind\":\"pivot\",\"title\":\"t\",\"opened\":\"2026-12-02\",\"buckets\":[$(B a "$(wv "$K3")")]}}"
inv "a bad wake" "$(P "$(B a "$(wv "$K2")" '"hold":"tomorrow"')")" "bad wake"
inv "a wake naming no bucket" "$(P "$(B a "$(wv "$K2")" '"hold":"bucket:nope"')")"
inv "a self wake" "$(P "$(B a "$(wv "$K2")" '"hold":"bucket:a"')")"
inv "a two-bucket cycle" "$(P "$(B a "$(wv "$K2")" '"hold":"bucket:b"'),$(B b "$(wv "$K3")" '"hold":"bucket:a"')")" "cycle"
inv "a three-bucket cycle" "$(P "$(B a "$(wv "$K2")" '"hold":"bucket:b"'),$(B b "$(wv "$K3")" '"hold":"bucket:c"'),$(B c "$(wv "$K4")" '"hold":"bucket:a"')")"
inv "a wake bucket with no key" "$(P "$(B a "$(wv "$K2")" '"hold":"bucket:e"'),$(B e '[]')")" "no key"
inv "a key missing from the mirror in a wake-named bucket" "$(P "$(B a "$(wv "$K2")" '"hold":"bucket:b"'),$(B b "$(wv "$K999")")")" "$K999 is not in the mirror"
inv "two overlays" "{\"plan\":{\"buckets\":[]},\"overlay\":[{\"kind\":\"pivot\",\"title\":\"t\",\"opened\":\"2026-12-02\",\"buckets\":[]},{\"kind\":\"pivot\",\"title\":\"u\",\"opened\":\"2026-12-02\",\"buckets\":[]}]}"
inv "an overlay kind that is none of the three" "{\"plan\":{\"buckets\":[]},\"overlay\":{\"kind\":\"party\",\"title\":\"t\",\"opened\":\"2026-12-02\",\"buckets\":[]}}"
inv "a key that is no ticket key" "$(P "$(B a '[["acme-2"]]')")"
inv "a key outside the candidate's two members" '{"plan":{"buckets":[]},"overlay":null,"extra":1}'
inv "a candidate that is no JSON" 'not json'
inv "a bucket id that is no string" '{"plan":{"buckets":[{"id":["x"],"title":"t","waves":[]}]},"overlay":null}'
inv "an overlay date that is no calendar day" '{"plan":{"buckets":[]},"overlay":{"kind":"pivot","title":"t","opened":"2026-02-30","buckets":[]}}'
inv "a title that cannot be encoded" '{"plan":{"buckets":[{"id":"a","title":"\ud800","waves":[]}]},"overlay":null}' "cannot be encoded"
cand inv "$(P "$(B a "$(wv "$K2" "$K2")")")"
bash "$SUT" apply --from "$WORK/inv.json" --confirm 000000000000 --words-file "$WORK/words.txt" --yes-file "$WORK/yes.txt" --decision 1908 > /dev/null 2>&1; check "invalid-candidate: apply refuses it too (rc 1)" "1" "$?"
check "invalid-candidate: nothing was appended" "$n0" "$(nlines)"
sh1="$(bash "$SUT" show --keys 2>&1)"
has "show: a bucket held on two wakes names the one that has not fired" "$sh1" "held (waits on bucket:b)"
lacks "show: the fired wake is not named" "$sh1" "waits on bucket:a"
mkkey 2 Done "title 2"
sh2="$(bash "$SUT" show --keys 2>&1)"
lacks "show: both wakes fired, so the bucket is no longer held" "$sh2" "held ("
mkkey 2 "To Do" "title 2"
has "show --keys: a done key is marked" "$sh1" "ACME-1 title one (done)"

export HIMMEL_FILL_ORDER="$SR/specs/priority/end.jsonl"
apply c2 "$(code_of c2)" 1910; check "overlay-end: the fixture record landed" "0" "$?"
cand c2m "{\"plan\":{\"buckets\":[{\"id\":\"p\",\"title\":\"Plan\",\"waves\":[[\"ACME-6\",\"ACME-7\"]]}]},\"overlay\":$(printf '%s' "$OV" | sed 's/"ACME-2","ACME-3"/"ACME-3","ACME-2"/')}"
has "propose: a reorder inside a bucket is listed as a change" "$(propose c2m)" "change place in the order: ACME-3, ACME-2"
oe="$(propose cend)"; check "overlay-end: propose exits 0" "0" "$?"
has "overlay-end: a key the plan names lands in that bucket" "$oe" "ACME-3 lands in plan bucket p"
has "overlay-end: a key no plan bucket names lands at today's version rank" "$oe" "ACME-2 lands at today's version rank"
has "overlay-end: another unfinished key lands at today's version rank" "$oe" "ACME-4 lands at today's version rank"
lacks "overlay-end: a done key has no landing line" "$oe" "ACME-1 lands"
has "overlay-end: a key whose hold is released is marked" "$oe" "ACME-5 held, now released"
has "overlay-end: the overlay's end is named" "$oe" "overlay ends"
export HIMMEL_FILL_ORDER="$REC"

export HIMMEL_FILL_ORDER="$SR/specs/priority/chain.jsonl"
CH="$HIMMEL_FILL_ORDER"
apply c1 "$(code_of c1)" 1920; apply c2 "$(code_of c2)" 1921; apply c3 "$(code_of c3)" 1922
check "chain: three revisions landed" "3" "$(nlines "$CH")"
check "chain: show --line names the path and the revision" "fill-order: $CH r3" "$(bash "$SUT" show --line)"
cp "$CH" "$WORK/chain.good"
printf '{garbage\n' >> "$CH"
check "chain: a corrupt last line leaves r3 in force and stale" "fill-order: $CH r3 stale" "$(bash "$SUT" show --line)"
bash "$SUT" propose --from "$WORK/c2.json" > /dev/null 2>&1; check "chain: propose on a stale record exits 5" "5" "$?"
bash "$SUT" apply --from "$WORK/c2.json" --confirm 000000000000 --words-file "$WORK/words.txt" --yes-file "$WORK/yes.txt" --decision 1923 > /dev/null 2>&1; check "apply-on-stale: apply on a stale record exits 5" "5" "$?"
check "apply-on-stale: nothing was appended" "4" "$(nlines "$CH")"
has "chain: the stale refusal names the first bad line" "$(bash "$SUT" propose --from "$WORK/c2.json" 2>&1)" "line 4"
python3 -I - "$WORK/chain.good" "$CH" <<'PYEOF'
import sys
rows = open(sys.argv[1], encoding='utf-8').read().split('\n')
rows[2] = 'not json at all'
open(sys.argv[2], 'w', encoding='utf-8').write('\n'.join(rows))
PYEOF
check "chain: a corrupted last line gives stale with r2 in force" "fill-order: $CH r2 stale" "$(bash "$SUT" show --line)"
python3 -I - "$WORK/chain.good" "$CH" <<'PYEOF'
import sys
rows = open(sys.argv[1], encoding='utf-8').read().split('\n')
rows[0] = rows[0].replace('cost first', 'COST FIRST')
open(sys.argv[2], 'w', encoding='utf-8').write('\n'.join(rows))
PYEOF
check "chain: an earlier line edited in place breaks prev, so r1 is in force and stale" "fill-order: $CH r1 stale" "$(bash "$SUT" show --line)"
has "chain: the report names the broken prev on line 2" "$(bash "$SUT" show 2>&1)" "line 2: prev"
python3 -I - "$WORK/chain.good" "$CH" <<'PYEOF'
import json, sys
rows = open(sys.argv[1], encoding='utf-8').read().split('\n')
d = json.loads(rows[2])
d['confirm'] = '0' * 12 if d['confirm'] != '0' * 12 else '1' * 12
rows[2] = json.dumps(d, separators=(',', ':'))
open(sys.argv[2], 'w', encoding='utf-8').write('\n'.join(rows))
PYEOF
check "chain: a bad confirm is reported and the revision before it is in force" "fill-order: $CH r2 stale" "$(bash "$SUT" show --line)"
has "chain: the report names the confirm" "$(bash "$SUT" show 2>&1)" "confirm"
python3 -I - "$WORK/chain.good" "$CH" <<'PYEOF'
import hashlib, json, sys
rows = open(sys.argv[1], encoding='utf-8').read().split('\n')
bad = {'rev': 4, 'prev': hashlib.sha256(rows[2].encode()).hexdigest(), 'confirm': '0' * 12, 'at': 't', 'by': 'b', 'decision': 1, 'words': 'w', 'yes': 'y',
       'plan': {'buckets': [{'id': ['x'], 'title': 't', 'waves': []}]}, 'overlay': None}
open(sys.argv[2], 'w', encoding='utf-8').write('\n'.join(rows[:3] + [json.dumps(bad), '']))
PYEOF
check "chain: a last line whose bucket id is no string leaves r3 in force and stale" "fill-order: $CH r3 stale" "$(bash "$SUT" show --line)"
lacks "chain: and the report holds no traceback" "$(bash "$SUT" show 2>&1)" "Traceback"
cp "$WORK/chain.good" "$CH"; printf '\377\376 not utf-8\n' >> "$CH"
check "chain: a last line that is no UTF-8 leaves r3 in force and stale" "fill-order: $CH r3 stale" "$(bash "$SUT" show --line)"
has "chain: the report names the decoding" "$(bash "$SUT" show 2>&1)" "line 4: not UTF-8"
printf 'garbage only\n' > "$CH"
check "chain: a file with no valid line is unreadable" "fill-order: $CH r? unreadable" "$(bash "$SUT" show --line)"
bash "$SUT" propose --from "$WORK/c1.json" > /dev/null 2>&1; check "chain: propose on an unreadable record exits 5" "5" "$?"
export HIMMEL_FILL_ORDER="$REC"

export HIMMEL_FILL_ORDER="$SR/specs/priority/cf.jsonl"
mkdir -p "$WORK/failhooks"; printf '#!/bin/sh\nexit 1\n' > "$WORK/failhooks/pre-commit"; chmod +x "$WORK/failhooks/pre-commit"
git -C "$SR" config core.hooksPath "$WORK/failhooks"
cfcode="$(code_of c1)"
apply c1 "$cfcode" 1930; check "apply-commit-fail: exits 4" "4" "$?"
check "apply-commit-fail: the line is in force" "1" "$(nlines "$HIMMEL_FILL_ORDER")"
has "apply-commit-fail: the message names the command to re-run" "$(cat "$WORK/apply.err")" "git -C"
git -C "$SR" config core.hooksPath /dev/null
export HIMMEL_FILL_ORDER="$REC"

export HIMMEL_FILL_ORDER="$SR/tracks.jsonl"
head -3 "$REC" > "$HIMMEL_FILL_ORDER"
cat > "$WORK/tracks.json" <<'JSON'
{"plan":{"buckets":[{"id":"p","title":"Plan","waves":[["ACME-6"]]}]},"overlay":null,
 "tracks":[
 {"id":"rest","title":"Rest","kind":"ordered","rank":8,"default":true},
 {"id":"a","title":"A","kind":"ordered","rank":1,"labels":["ui"]},
 {"id":"b","title":"B","kind":"ordered","rank":2,"sectors":["core"]},
 {"id":"c","title":"C","kind":"ordered","rank":3,"epics":["ACME-99"]},
 {"id":"d","title":"D","kind":"ordered","rank":4,"labels":["ui","docs"]},
 {"id":"e","title":"E","kind":"ordered","rank":5,"keys":["ACME-7"]},
 {"id":"f","title":"F","kind":"ordered","rank":6,"keys":["ACME-8"]},
 {"id":"g","title":"G","kind":"ordered","rank":7,"keys":["ACME-9"]},
 {"id":"cost","title":"Cost","kind":"parallel","keys":["ACME-2"],"labels":["cost"]}]}
JSON
cat > "$WORK/tickets.json" <<'JSON'
[{"key":"ACME-2","epic":"ACME-99"},{"key":"ACME-3","sector":"core","labels":["ui"]},
 {"key":"ACME-4","epic":"ACME-99","sector":"core"},{"key":"ACME-5","labels":["ui"]},
 {"key":"ACME-6"},{"key":"ACME-7"},{"key":"ACME-8"},{"key":"ACME-9"},
 {"key":"ACME-10","labels":["docs"]},{"key":"ACME-11","labels":["cost"]}]
JSON
export_tracks() { bash "$SUT" export-json --fill-order "$HIMMEL_FILL_ORDER" --tickets-json "$WORK/tickets.json"; }
bash "$SUT" export-json --fill-order "$HIMMEL_FILL_ORDER" --tickets-json "" >/dev/null 2>&1
check "tracks: reject an explicitly empty ticket path" 1 "$?"
bash "$SUT" export-json --fill-order "$HIMMEL_FILL_ORDER" >/dev/null
check "tracks: ticket snapshot is optional" 0 "$?"
export_tracks > "$WORK/legacy"
python3 -I - "$WORK/legacy" "$WORK/c2e.json" <<'PY'
import json, sys
old, cand = [json.load(open(p)) for p in sys.argv[1:]]
assert old['rev'] == 3 and not old['tracks'] and set(old['placements'].values()) == {None}
assert old['plan'] == cand['plan'] and old['overlay'] == cand['overlay']
PY
check "tracks: legacy r1-r3 retain plan and overlay" 0 "$?"
track_code="$(code_of tracks)"
sed 's/"Cost"/"Edited"/' "$WORK/tracks.json" > "$WORK/edited.json"
apply edited "$track_code" 1931; check "tracks: confirm binds track edits" 3 "$?"
apply tracks "$track_code" 1931; check "tracks: apply over r3" 0 "$?"
export_tracks > "$WORK/export"
export_tracks > "$WORK/repeat"
cmp -s "$WORK/export" "$WORK/repeat"; check "tracks: byte-stable export" 0 "$?"
python3 -I - "$HERE" "$WORK" "$HIMMEL_FILL_ORDER" <<'PY'
import json, sys
sys.path.insert(0, sys.argv[1])
import fill_order
def read(name):
    with open(sys.argv[2] + '/' + name) as f:
        return json.load(f)
o = fill_order.load(sys.argv[3])
data = read('export')
assert o.state == 'ok' and o.rev == data['rev'] == 4 and o.rank == {'ACME-6': (1, 0, 0, 0)}
assert o.tracks == data['tracks'] == read('tracks.json')['tracks']
expected = dict(enumerate(['cost','b','c','a','rest','e','f','g','d','cost'], 2))
assert data['placements'] == {'ACME-%d' % k:v for k,v in expected.items()}
assert data['placements'] == fill_order.resolve_tracks(o, read('tickets.json'))
PY
check "tracks: eight streams and parallel cost place all ten keys identically" 0 "$?"
for edit in 's/"cost","title"/"a","title"/' 's/"parallel"/"other"/' 's/"rank":1,/"default":true,/' \
            's/\["ACME-2"\]/"ACME-2"/' 's/ACME-99/bad/' 's/"labels"/"label"/' 's/"rank":2/"rank":true/'; do
    sed "$edit" "$WORK/tracks.json" > "$WORK/bad.json"
    propose bad >/dev/null; check "tracks: propose refuses $edit" 1 "$?"
    apply bad ignored 1932; check "tracks: apply refuses $edit" 1 "$?"
done
check "tracks: invalid edits never append" 4 "$(nlines "$HIMMEL_FILL_ORDER")"
for row in 'duplicate ticket ACME-2@@[{"key":"ACME-2"},{"key":"ACME-2"}]' 'must be an array@@{"key":"ACME-2"}' \
            'valid key@@[{"key":"nope"}]' 'labels array@@[{"key":"ACME-2","labels":"ui"}]' \
            'epic and sector@@[{"key":"ACME-2","epic":7}]' 'epic and sector@@[{"key":"ACME-2","sector":["core"]}]'; do
    snap="${row#*@@}"
    printf '%s' "$snap" > "$WORK/bad-tickets.json" || fail "tracks: could not write the $snap fixture"
    out="$(bash "$SUT" export-json --fill-order "$HIMMEL_FILL_ORDER" --tickets-json "$WORK/bad-tickets.json" 2>"$WORK/bad-err")"
    check "tracks: malformed snapshot $snap exits 1" 1 "$?"
    check "tracks: malformed snapshot $snap prints no placements" "" "$out"
    has "tracks: malformed snapshot $snap is refused by the validator" "$(cat "$WORK/bad-err")" "${row%%@@*}"
done

TM="$WORK/track-mirror"; mkdir -p "$TM"
mkticket() {
    printf -- '---\nkey: "ACME-%s"\nstatusCategory: "%s"\nfixVersions: %s\nlabels: %s\nparent: %s\nsector: %s\n---\n\nfixVersions: ["v9"]\n' \
        "$1" "$2" "$3" "$4" "$5" "$6" > "$TM/ACME-$1.md"
}
printf '%s' '{"plan":{"buckets":[]},"overlay":null,"tracks":[{"id":"main","title":"Main","kind":"ordered","keys":["ACME-1"],"epics":["ACME-99"],"sectors":["core"],"labels":["cost"]}]}' > "$WORK/strict.json"
export HIMMEL_FILL_ORDER="$SR/strict.jsonl"
apply strict "$(code_of strict)" 1933; check "check-tracks: fixture record applied" 0 "$?"
check_tracks() { HOLDS_MIRROR="$TM" bash "$SUT" check-tracks --fill-order "$HIMMEL_FILL_ORDER" "$@" 2>&1; }
mkticket 1 "To Do" '["v1"]' '[]' null null
mkticket 2 "In Progress" '["v1"]' '[]' '"ACME-99"' null
mkticket 3 "To Do" '["v1"]' '[]' null '"core"'
mkticket 4 "To Do" '["v1"]' '["cost"]' null null
mkticket 5 "Done" '["v1"]' '[]' null null
mkticket 6 "To Do" '["v2"]' '[]' null null
out="$(check_tracks --version v1)"; check "check-tracks: every open ticket placed" 0 "$?"
has "check-tracks: counts the open tickets" "$out" "4 open v1 tickets, all on a track"
mkticket 7 "To Do" '["v1"]' '["other"]' null null
out="$(check_tracks --version v1)"; check "check-tracks: an open ticket with no track fails" 1 "$?"
has "check-tracks: names the ticket" "$out" "no track: ACME-7"
lacks "check-tracks: a done ticket is not owed a track" "$out" "ACME-5"
lacks "check-tracks: another version is out of scope" "$out" "ACME-6"
out="$(check_tracks --version v3)"; check "check-tracks: a version no ticket carries is no pass" 5 "$?"
printf 'no frontmatter\n' > "$TM/ACME-8.md"
check_tracks --version v1 >/dev/null; check "check-tracks: an unreadable mirror file is no pass" 5 "$?"
rm "$TM/ACME-7.md"
printf -- '---\nstatusCategory: "To Do"\nfixVersions: ["v1"]\nlabels: ["cost"]\n' > "$TM/ACME-8.md"
check_tracks --version v1 >/dev/null; check "check-tracks: a truncated mirror file is no pass" 5 "$?"
mkticket 8 "To Do" '"v10"' '["cost"]' null null
check_tracks --version v1 >/dev/null; check "check-tracks: a version field that is not a list is no pass" 5 "$?"
rm "$TM/ACME-8.md"
HIMMEL_FILL_ORDER="$SR/none.jsonl" check_tracks --version v1 >/dev/null; check "check-tracks: no record is no pass" 5 "$?"
check_tracks >/dev/null; check "check-tracks: a version is required" 2 "$?"
export HIMMEL_FILL_ORDER="$REC"

allowed="scripts/handover/chief-kit/priority.sh
scripts/handover/chief-kit/fill_order.py
scripts/handover/chief-kit/test-priority.sh
scripts/handover/chief-kit/test-next-dispatchable.sh
scripts/handover/chief-kit/test-gen-briefs.sh
scripts/handover/chief/test-chief-b.sh
scripts/handover/chief-kit/test-chief-wait-pool.sh
scripts/handover/chief-kit/test-tick-fields-late.sh
docs/handover/chief-sections/fill-order.md"
hits="$(git -C "$REPO_ROOT" grep -l --untracked -e specs/priority -e HIMMEL_FILL_ORDER 2>/dev/null | sort)"
extra="$(printf '%s\n' "$hits" | grep -vxF "$allowed" | paste -sd, -)"
check "single-resolver: the scan found this suite" "yes" "$(printf '%s\n' "$hits" | grep -qxF scripts/handover/chief-kit/test-priority.sh && echo yes || echo no)"
check "single-resolver: no file outside the allow list names specs/priority or HIMMEL_FILL_ORDER" "" "$extra"

printf '\n%d failure(s)\n' "$fails"
[ "$fails" -eq 0 ]
