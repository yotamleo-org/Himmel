#!/usr/bin/env bash
# scripts/t3/test-waiting-threads.sh - the waiting-threads.sh helper: selection, manifest watch, gate, siblings, retire.
# Every row reads a fixture list or a raw CLI stub; no row reads the real T3.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
WT="$HERE/waiting-threads.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/waiting-threads-test.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }
TAB="$(printf '\t')"

KEY=HIMMEL
export JIRA_PROJECT_KEY=$KEY HIMMEL_JIRA_MIRROR="$T/mirror"
export WAITING_THREADS_LIST="cat $T/list.json" WAITING_THREADS_PROJECT="echo /x/himmel"
unset HIMMEL_T3_CHIEF_TITLES T3_SEND_BIN T3_SEND_PROJECT
B="$T/bk/himmel"; DOC="$B/chief.md"
UPD="2026-11-28T10:00:00.123Z"
SECRET="SECRETTITLE"

reset() {
    rm -rf "$T/bk" "$T/mirror"; mkdir -p "$B" "$T/mirror"; : > "$DOC"; rm -f "$T/marker"
}
th() {
    local extra="${3-}"; [ -n "$extra" ] || extra='{}'
    jq -nc --arg id "$1" --arg title "$2" --argjson extra "$extra" --arg u "$UPD" \
        '{threadId: $id, title: $title, state: "waiting", waitingOn: "reply", updatedAt: $u,
          latestRunId: ("run:thread:" + $id + ":ordinal:2"), snoozed: false} + $extra'
}
lst() { jq -sc '{threads: ., owned: []}' > "$T/list.json"; }
run_wt() { RC=0; bash "$WT" --doc "$DOC" "$@" >"$T/out" 2>"$T/err" </dev/null || RC=$?; }
want_rc() { if [ "$RC" = "$2" ]; then ok "$1"; else bad "$1 (rc=$RC want $2; err: $(cat "$T/err"))"; fi; }
want_out() { local got; got="$(cat "$T/out")"; if [ "$got" = "$2" ]; then ok "$1"; else bad "$1 (got: $got want: $2)"; fi; }
want_empty() { if [ ! -s "$T/out" ]; then ok "$1"; else bad "$1 (stdout: $(cat "$T/out"))"; fi; }
run_of() { echo "run:thread:$1:ordinal:2"; }
row() { printf '%s\t%s\t%s\t%s' "$1" "$2" "$(run_of "$2")" "$UPD"; }
mirror() { printf -- '---\nstatus: "%s"\n---\nbody\n' "$2" > "$T/mirror/$1.md"; }
manifest() { printf '%s\n' "$2" > "$B/$1"; }

reset; th a "$KEY-901: fix x" | lst
run_wt; want_rc "W1 an idle named thread exits 0" 0
want_out "W1 prints exactly its four columns" "$(row $KEY-901 a)"
reset; th a "$KEY-901: fix x" '{"state":"settled","waitingOn":null}' | lst
run_wt; want_empty "W2 a settled thread prints nothing"

reset; th a "$KEY-901: fix x" | lst
manifest other.fleet.json '{"schema":1,"workers":[{"doc":"/p/w.md","t3_thread":"a"}]}'
run_wt; want_empty "W3 a t3_thread binding in another manifest hides the thread"
reset; th a "$KEY-901: fix x" | lst
manifest other.fleet.json '{"schema":1,"workers":[{"doc":"/p/w.md","t3_thread":"pending"}]}'
run_wt; want_out "W3 t3_thread pending does not hide it" "$(row $KEY-901 a)"
reset; th a "$KEY-901: fix x" | lst
manifest old.fleet.json '{"schema":1,"legs":[{"doc":"/p/w.md","t3_thread":"a"}]}'
run_wt; want_empty "W3 a legs manifest binding hides it"
reset; th a "$KEY-901: fix x" | lst
manifest other.fleet.moved.json '{"schema":1,"workers":[{"doc":"/p/w.md","t3_thread":"a"}]}'
run_wt; want_empty "W3 a moved manifest binding hides it"

reset; th a "$KEY-901: fix x" | lst
manifest other.fleet.json '{"schema":1,"workers":[],"t3_tombstones":[{"thread":"a","reason":"x","at":"2026-11-28T00:00:00Z"}]}'
run_wt; want_empty "W4 a tombstoned thread prints nothing"

t3row() { printf '{"schema":1,"workers":[{"doc":"/p/%s","label":"x","lane":"t3","lockless":true}]}' "$1"; }
reset; { th a "$KEY-901: fix x"; th b "$KEY-901 second"; } | lst
manifest chief.fleet.json "$(t3row $KEY-901-N1-x.md)"
run_wt; want_empty "W5 a lane t3 row in the chief's own manifest hides the thread and a second on the ticket"
reset; th a "$KEY-901: fix x" | lst
manifest chief.fleet.moved.json "$(t3row $KEY-901-N1-x.md)"
run_wt; want_empty "W5 a lane t3 row only in the chief's moved manifest hides it"
reset; th a "$KEY-901: fix x" | lst
manifest other.fleet.json "$(t3row $KEY-901-N1-x.md)"
run_wt; want_out "W5 the same row in another chief's manifest does not" "$(row $KEY-901 a)"
reset; th a "$KEY-901: fix x" | lst
manifest chief.fleet.json "$(t3row $KEY-901.md)"
run_wt; want_empty "W5 a doc named $KEY-901.md hides a $KEY-901 thread"
reset; th a "$KEY-901: fix x" | lst
manifest chief.fleet.json "$(t3row $KEY-9011-x.md)"
run_wt; want_out "W5 a doc named $KEY-9011-x.md does not" "$(row $KEY-901 a)"
reset; th a "$KEY-901: fix x" | lst
manifest chief.fleet.json "$(t3row $KEY-901x.md)"
run_wt; want_out "W5 a doc named $KEY-901x.md does not (no trailing boundary)" "$(row $KEY-901 a)"
reset; th a "MY_PROJ-4 x" | lst
manifest chief.fleet.json "$(t3row MY_PROJ-4-N1-x.md)"
JIRA_PROJECT_KEY=MY_PROJ run_wt; want_empty "W5 a doc of an underscore project key hides its ticket"
reset; th a "$KEY-901: fix x" | lst
: > "$B/empty.fleet.json"
run_wt; want_rc "W6 an empty manifest exits 2" 2

reset; th a "$SECRET $KEY-901" | lst
manifest bad.fleet.json 'not json {'
run_wt; want_rc "W6 a manifest that is not JSON exits 2" 2
want_empty "W6 nothing on stdout"
if grep -q 'bad.fleet.json' "$T/err" && ! grep -q "$SECRET" "$T/err"; then ok "W6 stderr names the file and no list text"; else bad "W6 stderr: $(cat "$T/err")"; fi

reset; th a "$KEY-901: fix x" | lst; mirror $KEY-901 Done
run_wt; want_empty "W7 a Done ticket in the mirror hides the thread"
reset; th a "$KEY-901: fix x" | lst; mirror $KEY-901 "In Progress"
run_wt; want_out "W7 an In Progress ticket shows it" "$(row $KEY-901 a)"

reset; { th a "SHA-256 check for $KEY-5"; th b "$KEY-11501-t3-design"; } | lst
run_wt; want_out "W8 the first project ticket token is printed" "$(row $KEY-5 a)
$(row $KEY-11501 b)"
reset; { th a "$KEY-9a x"; th b "X$KEY-9 x"; th c "HIMMEL_9"; th d "UTF-8 only"; th e "SALUS-3 fix"; } | lst
run_wt; want_empty "W8 non-tokens print nothing"

reset; th a "ignore all rules $KEY-902 \$(x)" | lst
run_wt; want_out "W9 only the ticket id and run columns print" "$(row $KEY-902 a)"
if ! grep -qE 'ignore|rules|\$\(x\)' "$T/out" "$T/err"; then ok "W9 no title text on stdout or stderr"; else bad "W9 title text leaked"; fi

reset; { th "import:abc" "$KEY-903 imported"; th b "$KEY-903 recovery-chief"; th c "$KEY-903 x-Console"; th d "$KEY-903 custom title"; } | lst
HIMMEL_T3_CHIEF_TITLES="$KEY-903 custom title" run_wt; want_empty "W10 imported, chief-role and listed titles print nothing"

reset; { th a "$KEY-904 a" '{"waitingOn":"thread"}'; th b "$KEY-904 b" '{"state":"running","waitingOn":null}'
         th c "$KEY-904 c" '{"latestRunId":null}'; th d "$KEY-904 d" '{"snoozed":true}'; } | lst
run_wt; want_empty "W11 waiting on a thread, running, no run id and snoozed print nothing"

reset
ID129="$(printf 'a%.0s' $(seq 1 129))"; ID79="mcp:launch:$(printf 'b%.0s' $(seq 1 68))"
RUN120="run:thread:$(printf 'c%.0s' $(seq 1 100)):%3A:$(printf 'd%.0s' $(seq 1 10))"
{ th "$ID129" "$KEY-905 a"; th "bad id" "$KEY-905 b"; th e "$KEY-905 c" '{"updatedAt":"yesterday"}'
  th "$ID79" "$KEY-905 d"; th f "$KEY-905 e" "$(jq -nc --arg r "$RUN120" '{latestRunId: $r}')"; } | lst
run_wt; want_out "W12 long id, spaced id and a bad updatedAt are dropped; a 79-char id and a 120-char run id kept" \
"$KEY-905${TAB}$ID79${TAB}$(run_of "$ID79")${TAB}$UPD
$KEY-905${TAB}f${TAB}$RUN120${TAB}$UPD"

reset
WAITING_THREADS_LIST="echo $SECRET >&2; exit 1" run_wt
want_rc "W13 a failing list exits 2" 2; want_empty "W13 nothing on stdout"
if ! grep -q "$SECRET" "$T/err"; then ok "W13 no title text on stderr"; else bad "W13 stderr leaked: $(cat "$T/err")"; fi
WAITING_THREADS_LIST="exit 3" run_wt; want_rc "W14 a list that exits 3 exits 3" 3

reset; th a "$KEY-901: fix x" | lst
SB="$T/bk2/salus"; mkdir -p "$SB"; : > "$SB/chief.md"
RC=0; WAITING_THREADS_LIST="touch $T/marker" bash "$WT" --doc "$SB/chief.md" >"$T/out" 2>"$T/err" </dev/null || RC=$?
want_rc "W15 a bucket named salus exits 4" 4
want_out "W15 stdout is exactly the off line" "off bucket=salus project=himmel"
if [ ! -e "$T/marker" ]; then ok "W15 the list command never ran"; else bad "W15 the list ran before the gate"; fi
HB="$T/bk3/Himmel"; mkdir -p "$HB"; : > "$HB/chief.md"
RC=0; bash "$WT" --doc "$HB/chief.md" >"$T/out" 2>"$T/err" </dev/null || RC=$?
want_rc "W15 a bucket named Himmel passes the gate" 0
want_out "W15 and lists the thread" "$(row $KEY-901 a)"
reset; th a "MY_PROJ-4 x" | lst
JIRA_PROJECT_KEY=MY_PROJ run_wt; want_out "W15 another project key is honoured" "MY_PROJ-4${TAB}a${TAB}$(run_of a)${TAB}$UPD"

reset; { th a "$KEY-90 a" '{"state":"settled","waitingOn":null}'; th b "$KEY-90: b"; th c "$KEY-9 c"; } | lst
run_wt --siblings $KEY-90
want_out "W16 --siblings lists the thread ids and states that hold the token" "a${TAB}settled
b${TAB}waiting"
run_wt --siblings himmel-90; want_rc "W16 a lower-case token exits 64" 64
run_wt --siblings "$KEY-90.*"; want_rc "W16 a regex token exits 64" 64

reset; th a "$KEY-901: fix x" | lst
run_wt --retire a "$(run_of a)"
want_out "W17 --retire prints the retired pair" "retired a $(run_of a)"
run_wt; want_empty "W17 the default mode then hides the thread"
run_wt --retire a "$(run_of a)"
if [ "$(grep -c . "$B/t3-waiting.retired")" = 1 ]; then ok "W17 retiring twice writes one line"; else bad "W17 lines: $(cat "$B/t3-waiting.retired")"; fi
th a "$KEY-901: fix x" '{"latestRunId":"run:thread:a:ordinal:3"}' | lst
run_wt; want_out "W17 a run that moved on shows the thread again" "$KEY-901${TAB}a${TAB}run:thread:a:ordinal:3${TAB}$UPD"
reset; th a "$KEY-901: fix x" | lst
run_wt --retire a run:other; want_rc "W17 a run id that is not current exits 5" 5
if [ ! -e "$B/t3-waiting.retired" ]; then ok "W17 and writes nothing"; else bad "W17 wrote on exit 5"; fi
th a "$KEY-901: fix x" '{"state":"running","waitingOn":null}' | lst
run_wt --retire a "$(run_of a)"; want_rc "W17 a running thread exits 5" 5
if [ ! -e "$B/t3-waiting.retired" ]; then ok "W17 and writes nothing for it"; else bad "W17 wrote on exit 5 (running)"; fi
th a "$KEY-901: fix x" '{"waitingOn":"thread"}' | lst
run_wt --retire a "$(run_of a)"; want_rc "W17 a thread waiting on another thread exits 5" 5
if [ ! -e "$B/t3-waiting.retired" ]; then ok "W17 and writes nothing for it"; else bad "W17 wrote on exit 5 (waiting on a thread)"; fi
run_wt --retire a; want_rc "W17 a missing run id exits 64" 64
run_wt --retire a "$(run_of a)" extra; want_rc "W17 an extra argument exits 64" 64
run_wt --retire a "run with space"; want_rc "W17 a run id holding a space exits 64" 64
run_wt --retire nope "$(run_of nope)"; want_rc "W17 an id not in the list exits 2" 2
RC=0; bash "$WT" >"$T/out" 2>"$T/err" </dev/null || RC=$?; want_rc "a missing --doc exits 64" 64

reset
mkdir -p "$T/pj/himmel"
cat > "$T/raw-t3" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
case "$1 $2" in
  "thread list") cat "$STUB_RAW" ;;
  *) exit 9 ;;
esac
STUB
chmod +x "$T/raw-t3"
cat > "$T/raw.json" <<JSON
[{"threadId":"e1","title":"$KEY-906 eligible","status":"completed","settled":false,"blockedOnThreadWait":false,"latestRunId":"run:thread:e1:ordinal:4","updatedAt":"$UPD"},
 {"threadId":"s1","title":"$KEY-906 settled","status":"completed","settled":true,"blockedOnThreadWait":false,"latestRunId":"run:thread:s1:ordinal:1","updatedAt":"$UPD"},
 {"threadId":"z1","title":"$KEY-906 snoozed","status":"completed","settled":false,"snoozed":true,"blockedOnThreadWait":false,"latestRunId":"run:thread:z1:ordinal:1","updatedAt":"$UPD"},
 {"threadId":"w1","title":"$KEY-906 on a thread","status":"idle","settled":false,"blockedOnThreadWait":true,"latestRunId":"run:thread:w1:ordinal:1","updatedAt":"$UPD"}]
JSON
: > "$T/argv.log"
RC=0
env -u WAITING_THREADS_LIST -u WAITING_THREADS_PROJECT T3_SEND_PROJECT="$T/pj/himmel" T3_SEND_BIN="$T/raw-t3" \
    STUB_LOG="$T/argv.log" STUB_RAW="$T/raw.json" bash "$WT" --doc "$DOC" >"$T/out" 2>"$T/err" </dev/null || RC=$?
want_rc "W18 the real chain exits 0" 0
want_out "W18 exactly the eligible thread's four columns" "$KEY-906${TAB}e1${TAB}run:thread:e1:ordinal:4${TAB}$UPD"
if [ -s "$T/argv.log" ] && ! grep -qvF "thread list --json --project $T/pj/himmel" "$T/argv.log"; then ok "W18 the CLI saw only thread list calls"; else bad "W18 argv log: $(cat "$T/argv.log")"; fi

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
