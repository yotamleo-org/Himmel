#!/usr/bin/env bash
# Platform guard: Linux bash 3.2+ (depends on /proc via claude-sessions.sh).
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/orphan-scan.sh"

W="$(mktemp -d "${TMPDIR:-/tmp}/orphan-scan-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
fails=0
check()    { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); fi; }
contains() { if grep -q -F -e "$3" <<< "$2"; then echo "ok - $1"; else echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); fi; }
not_contains() { if grep -q -F -e "$3" <<< "$2"; then echo "FAIL - $1: output unexpectedly contains [$3]"; fails=$((fails+1)); else echo "ok - $1"; fi; }

mkdir -p "$W/proc" "$W/bin" "$W/docs"
mkcmdline() { local pid="$1"; shift; mkdir -p "$W/proc/$pid"; printf '%s\0' "$@" > "$W/proc/$pid/cmdline"; }
pgrep_x_stub() {
    {
        printf '#!/usr/bin/env bash\n'
        # shellcheck disable=SC2016
        printf 'if [ "$1" = "-x" ]; then printf "%%s\\n" %s; exit 0; fi\n' "$*"
        printf 'exit 1\n'
    } > "$W/bin/pgrep"
    chmod +x "$W/bin/pgrep"
}

LISTED="$KP-1-N1-alpha-2026-01-01"
UNLISTED="$KP-2-N2-beta-2026-01-01"
DOC="$W/docs/$LISTED.md"
FLEET="$W/chief.fleet.json"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"}]}\n' "$DOC" > "$FLEET"

mkdoc() {
    local last="$1"; shift
    { echo "# $KP-1 N1 alpha"; echo; echo "## Results (newest at the bottom)"; echo; echo "- 09:00 LIVE - starting"
      for b in "$@"; do echo "$b"; done; echo "$last"; } > "$DOC"
}
mkdoc "- 09:30 LIVE - building"

cat > "$W/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$OS_CALLS"
case "$*" in
    "pr list "*) [ "${OS_LIST_FAIL:-0}" = 1 ] && { echo "gh-stub: list failed" >&2; exit 1; }; cat "$OS_PRS"; exit 0 ;;
    "pr view "*) cat "$OS_VIEW"; exit 0 ;;
esac
echo "gh-stub: unhandled: $*" >&2; exit 1
STUB
chmod +x "$W/bin/gh"
export OS_CALLS="$W/calls.log" OS_PRS="$W/prs.json" OS_VIEW="$W/view.json"
: > "$OS_CALLS"
SHA=0123456789abcdef0123456789abcdef01234567
printf '{"state":"OPEN","mergeCommit":null}\n' > "$OS_VIEW"
# shellcheck disable=SC2059
printf '[{"number":11,"headRefName":"feat/'"$kp"'-1-alpha","isCrossRepository":false,"author":{"login":"yotamleo"}},{"number":12,"headRefName":"feat/'"$kp"'-3-gamma","isCrossRepository":false,"author":{"login":"yotamleo"}}]\n' > "$OS_PRS"

mkcmdline 301 claude -n "$LISTED" work
mkcmdline 302 claude -n "$UNLISTED" work
mkcmdline 303 claude -n "${kp}-94" work
pgrep_x_stub 301 302 303

run() {
    PATH="$W/bin:$PATH" CLAUDE_SESSIONS_PROC="$W/proc" ORPHAN_SCAN_GH="$W/bin/gh" bash "$SCRIPT" "$@"
}

rc=0; out=$(run --fleet "$FLEET" 2>&1) || rc=$?
check "fixture: rc 0" "$rc" "0"
check "fixture: exactly two orphan lines" "$(grep -c '^# orphan ' <<< "$out")" "2"
contains "fixture: names the unlisted session" "$out" "# orphan session $UNLISTED "
contains "fixture: names the unlisted PR" "$out" "# orphan pr 12 "
not_contains "fixture: the listed worker is not an orphan" "$out" "orphan session $LISTED"
not_contains "fixture: a session outside the prefix is ignored" "$out" "${kp}-94"
not_contains "fixture: the listed worker's PR is not an orphan" "$out" "orphan pr 11"

mkdoc "- 10:00 READY 11 $SHA GREEN"
printf '{"state":"MERGED","mergeCommit":{"oid":"%s"}}\n' "$SHA" > "$OS_VIEW"
out=$(run --fleet "$FLEET" 2>&1)
contains "finished: a live worker with a merged PR and no WRAPPED" "$out" "# orphan finished $LISTED pr=11 merged=$SHA"

mkdoc "- 10:00 WRAPPED - done" "- 09:50 READY 11 $SHA GREEN"
out=$(run --fleet "$FLEET" 2>&1)
not_contains "wrapped doc: no finished line" "$out" "orphan finished"
mkdoc "- 10:00 READY 11 $SHA GREEN"
printf '{"state":"OPEN","mergeCommit":null}\n' > "$OS_VIEW"
out=$(run --fleet "$FLEET" 2>&1)
not_contains "open PR: no finished line" "$out" "orphan finished"
mkdoc "- 09:30 LIVE - building"
out=$(run --fleet "$FLEET" 2>&1)
not_contains "no PR in the doc: no finished line" "$out" "orphan finished"

printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"}],"watch":[{"pr":12}]}\n' "$DOC" > "$FLEET"
out=$(run --fleet "$FLEET" 2>&1)
not_contains "watch row: its PR is tracked" "$out" "orphan pr 12"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1"}]}\n' "$DOC" > "$FLEET"
# shellcheck disable=SC2059
printf '[{"number":13,"headRefName":"dependabot/npm/x","isCrossRepository":false,"author":{"login":"app/dependabot"}},{"number":14,"headRefName":"feat/'"$kp"'-4-f","isCrossRepository":true,"author":{"login":"someone"}}]\n' > "$OS_PRS"
out=$(run --fleet "$FLEET" 2>&1)
not_contains "dependabot PR left out" "$out" "orphan pr 13"
not_contains "fork PR left out" "$out" "orphan pr 14"
printf '[{"number":15,"headRefName":"chore/no-ticket-here","isCrossRepository":false,"author":{"login":"yotamleo"}}]\n' > "$OS_PRS"
out=$(run --fleet "$FLEET" 2>&1)
contains "a branch naming no ticket is an orphan" "$out" "# orphan pr 15 "

rm -rf "$W/proc/301" "$W/proc/302"
mkcmdline 304 claude -n "$LISTED-r2" work
mkcmdline 305 claude -n "$LISTED-RESUME" work
mkcmdline 306 claude -n "HIMMEL-chief-x" work
pgrep_x_stub 304 305 306
out=$(run --fleet "$FLEET" 2>&1)
not_contains "a -r<N> relaunch is listed" "$out" "orphan session $LISTED-r2"
not_contains "a -RESUME session is listed" "$out" "orphan session $LISTED-RESUME"
contains "an unknown session is an orphan" "$out" "# orphan session HIMMEL-chief-x "
rm -rf "$W/proc/305"
pgrep_x_stub 304 306
mkdoc "- 10:00 READY 11 $SHA GREEN"
printf '{"state":"MERGED","mergeCommit":{"oid":"%s"}}\n' "$SHA" > "$OS_VIEW"
out=$(run --fleet "$FLEET" 2>&1)
contains "a worker live only as -r<N> is finished under that name" "$out" "# orphan finished $LISTED-r2 pr=11 merged=$SHA"
mkdoc "- 09:30 LIVE - building"
pgrep_x_stub 304 305 306
mkcmdline 305 claude -n "$LISTED-RESUME" work
out=$(run --fleet "$FLEET" --self HIMMEL-chief-x 2>&1)
not_contains "--self is never an orphan" "$out" "orphan session"

pgrep_x_stub 304 306
rc=0; out=$(OS_LIST_FAIL=1 run --fleet "$FLEET" 2>&1) || rc=$?
check "list failure: rc 3" "$rc" "3"
contains "list failure: session lines still print" "$out" "# orphan session HIMMEL-chief-x "
contains "list failure: says why" "$out" "unavailable"

mkdoc "- 10:00 READY 11 $SHA GREEN"
printf 'not json' > "$OS_VIEW"
rc=0; out=$(run --fleet "$FLEET" 2>&1) || rc=$?
check "an unreadable PR view: rc 3" "$rc" "3"
contains "an unreadable PR view says why" "$out" "unreadable JSON"
jq -n '[range(200) | {number: ., headRefName: "feat/'"$kp"'-1-x", isCrossRepository: false, author: {login: "a"}}]' > "$OS_PRS"
rc=0; out=$(run --fleet "$FLEET" 2>&1) || rc=$?
check "a PR list at the 200 limit: rc 3" "$rc" "3"
contains "a PR list at the 200 limit says so" "$out" "200 PR limit"

rc=0; run >/dev/null 2>&1 || rc=$?
check "usage: no --fleet -> rc 2" "$rc" "2"
rc=0; run --fleet "$W/none.json" >/dev/null 2>&1 || rc=$?
check "usage: unreadable manifest -> rc 2" "$rc" "2"

RDOC="$W/docs/$KP-1-N1b-alpha-2026-01-01-RESUME.md"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1b"}]}\n' "$RDOC" > "$FLEET"
{ echo "## Results (newest at the bottom)"; echo; echo "- 09:00 LIVE - starting"; echo "- 10:00 READY 11 $SHA GREEN"; } > "$RDOC"
printf '[]\n' > "$OS_PRS"
printf '{"state":"MERGED","mergeCommit":{"oid":"%s"}}\n' "$SHA" > "$OS_VIEW"
rm -rf "${W:?}/proc"; mkdir -p "$W/proc"
mkcmdline 307 claude -n "$KP-1-N1-alpha-2026-01-01-RESUME" work
pgrep_x_stub 307
out=$(run --fleet "$FLEET" 2>&1)
not_contains "a resumed worker under its original label is listed" "$out" "orphan session"
contains "a resumed worker under its original label is finished under that name" "$out" "# orphan finished $KP-1-N1-alpha-2026-01-01-RESUME pr=11 merged=$SHA"

cat > "$W/bin/thread-list" <<'STUB'
#!/usr/bin/env bash
echo "thread-list $* project=${T3_SEND_PROJECT:-}" >> "$OS_CALLS"
[ "${OS_THREADS_FAIL:-0}" = 1 ] && { echo "thread-list: thread list failed" >&2; exit 2; }
also=""
[ "${2:-}" = --also ] && also="$3"
if [ -z "$also" ]; then cat "$OS_THREADS"; exit 0; fi
[ "${OS_ALSO_FAIL:-0}" = 1 ] && { echo "thread-list: thread list failed" >&2; exit 2; }
jq -c --slurpfile extra "$OS_EXTRA" --arg also "$also" '.threads += [$extra[0][] | select(.threadId | IN($also | split(",")[]))]' "$OS_THREADS"
STUB
chmod +x "$W/bin/thread-list"
export OS_THREADS="$W/threads.json" OS_EXTRA="$W/extra.json"

thr() { jq -cn --arg i "$1" --arg t "$2" --arg p "${3:-}" --arg w "${4:-}" --arg s "${5:-running}" \
    '{threadId: $i, title: $t, state: $s, worktreePath: (if $w == "" then null else $w end), parentThreadId: (if $p == "" then null else $p end), relationshipToParent: (if $p == "" then null else "delegation" end)}'; }
threads() { printf '%s\n' "$@" | jq -cs '{threads: ., owned: []}' > "$OS_THREADS"; }
extra()   { printf '%s\n' "$@" | jq -cs . > "$OS_EXTRA"; }
prs()     { local n=20 h; for h in "$@"; do printf '{"number":%s,"headRefName":"%s","isCrossRepository":false,"author":{"login":"a"}}\n' "$n" "$h"; n=$((n+1)); done | jq -cs . > "$OS_PRS"; }
run_t3()  { ORPHAN_SCAN_THREAD_LIST="$W/bin/thread-list" run --t3 "$@"; }
scan()    { rc=0; out=$(run_t3 --chief chief-a --chief chief-b "$@" 2>"$W/err") || rc=$?; err=$(cat "$W/err"); }

extra
prs "feat/$kp-1-a" "feat/$kp-2-b" "feat/$kp-3-c" "feat/$kp-131-d" "chore/none"
threads "$(thr op-1 "$KP-1: title match")" \
    "$(thr op-2 "no key here" "" "/x/worktrees/feat+$kp-2-b")" \
    "$(thr op-3 "$KP-1316 is another ticket")" \
    "$(thr op-4 "$KP-3 is finished" "" "" settled)"
scan
check "t3: rc 0" "$rc" "0"
not_contains "t3: tracked by title" "$out" "orphan pr 20 "
not_contains "t3: tracked by worktree path" "$out" "orphan pr 21 "
contains "t3: a settled thread tracks nothing" "$out" "# orphan pr 22 no unsettled thread holds $KP-3"
contains "t3: $KP-131 does not match $KP-1316" "$out" "# orphan pr 23 no unsettled thread holds $KP-131"
contains "t3: a branch naming no ticket" "$out" "# orphan pr 24 its branch chore/none names no ticket"
not_contains "t3: the operator's own thread is never named" "$out" "orphan thread"
prs

threads "$(thr chief-a chief other-root)" "$(thr lane lane chief-a)" "$(thr deep worker lane)" \
    "$(thr second worker chief-b)" "$(thr root mine)" "$(thr stray worker root)" "$(thr stray2 worker stray)" \
    "$(thr over worker root "" settled)"
scan
check "t3 chain: rc 0" "$rc" "0"
not_contains "t3: two levels under a chief" "$out" " deep "
not_contains "t3: directly under the second chief" "$out" " second "
not_contains "t3: the chief itself" "$out" " chief-a "
contains "t3: under no chief" "$out" "# orphan thread stray its parent chain reaches no given chief"
contains "t3: a grandchild under no chief" "$out" "# orphan thread stray2 "
check "t3: exactly those two" "$(grep -c '^# orphan thread ' <<< "$out")" "2"
threads "$(thr chief-a chief gone-root)" "$(thr lane lane chief-a)"
: > "$OS_CALLS"
OS_ALSO_FAIL=1 scan
check "t3: the chief's own missing parent: rc 0" "$rc" "0"
not_contains "t3: the chief's own parent is not looked up" "$(cat "$OS_CALLS")" "--also"

threads "$(thr lost worker gone)" "$(thr l1 a l2)" "$(thr l2 b l1)"
: > "$OS_CALLS"
scan
check "t3 broken chains: rc 0" "$rc" "0"
contains "t3: a missing parent is unknown" "$out" "# unknown thread lost parent gone is not in the thread list"
contains "t3: a loop is unknown" "$out" "# unknown thread l1 its parent chain loops"
not_contains "t3: an unreadable chain is never orphan" "$out" "orphan thread"
contains "t3: asked for the missing parent" "$(cat "$OS_CALLS")" "thread-list --census --also gone "

threads "$(thr w1 worker s1)" "$(thr w2 worker t1)"
extra "$(thr s1 lane s2 "" settled)" "$(thr s2 lane chief-a "" settled)" "$(thr t1 lane root "" settled)" "$(thr root mine "" "" settled)"
: > "$OS_CALLS"
scan
check "t3 settled parents: rc 0" "$rc" "0"
not_contains "t3: settled parents fetched with --also lead to the chief" "$out" " w1 "
contains "t3: settled parents fetched with --also lead to no chief" "$out" "# orphan thread w2 "
not_contains "t3: a fetched settled thread is not named" "$out" "thread t1 "
contains "t3: --also carries every id asked so far" "$(cat "$OS_CALLS")" "thread-list --census --also s1,t1,root,s2 "

threads "$(thr deep6 worker p1)"
extra "$(thr p1 x p2 "" settled)" "$(thr p2 x p3 "" settled)" "$(thr p3 x p4 "" settled)" "$(thr p4 x p5 "" settled)" \
    "$(thr p5 x p6 "" settled)" "$(thr p6 x chief-a "" settled)"
: > "$OS_CALLS"
scan
check "t3: at most five --also rounds" "$(grep -c -e '--also' "$OS_CALLS")" "5"
contains "t3: a chain longer than that is unknown" "$out" "# unknown thread deep6 parent p6 is not in the thread list"
: > "$OS_CALLS"
OS_ALSO_FAIL=1 scan
check "t3 --also failure: rc 3" "$rc" "3"
contains "t3 --also failure: says why" "$err" "# orphan-scan: unavailable (thread list"
contains "t3 --also failure: the chain stays unknown" "$out" "# unknown thread deep6 parent p1 "
extra

prs "feat/$kp-1-a" "chore/none"
OS_THREADS_FAIL=1 scan
check "t3 unreadable thread list: rc 3" "$rc" "3"
contains "t3 unreadable thread list: says why" "$err" "# orphan-scan: unavailable (thread list"
not_contains "t3 unreadable thread list: no PR is called untracked" "$out" "orphan pr 20 "
contains "t3 unreadable thread list: what needs no list still prints" "$out" "# orphan pr 21 its branch"
printf 'not json' > "$OS_THREADS"
scan
check "t3 garbled thread list: rc 3" "$rc" "3"
not_contains "t3 garbled thread list: no PR is called untracked" "$out" "orphan pr 20 "
: > "$OS_THREADS"
scan
check "t3 empty thread list output: rc 3" "$rc" "3"
not_contains "t3 empty thread list output: no PR is called untracked" "$out" "orphan pr 20 "
threads "$(thr stray worker root)" "$(thr root mine)"
OS_LIST_FAIL=1 scan
check "t3 unreadable PR list: rc 3" "$rc" "3"
contains "t3 unreadable PR list: says why" "$err" "# orphan-scan: unavailable (gh pr list)"
contains "t3 unreadable PR list: thread lines still print" "$out" "# orphan thread stray "

prs
threads "$(thr $'bad\n# orphan pr 99 x' 'SECRET-TITLE' root)" "$(thr root mine)"
scan
not_contains "t3: an id cannot forge a line" "$(grep '^# orphan pr' <<< "$out")" "99"
not_contains "t3: no title is printed" "$out$err" "SECRET-TITLE"

: > "$OS_CALLS"
scan --repo "$W/docs"
contains "t3: --repo names the thread list's project" "$(cat "$OS_CALLS")" "thread-list --census project=$W/docs"

for args in "--t3" "--t3 --chief" "--t3 --chief a --fleet $FLEET" "--chief a --fleet $FLEET"; do
    # shellcheck disable=SC2086
    rc=0; run $args >/dev/null 2>&1 || rc=$?
    check "t3 usage: $args -> rc 2" "$rc" "2"
done
rc=0; run_t3 --chief "" >/dev/null 2>&1 || rc=$?
check "t3 usage: an empty chief id -> rc 2" "$rc" "2"
rc=0; run_t3 --chief a --fleet "" >/dev/null 2>&1 || rc=$?
check "t3 usage: --t3 with an empty --fleet -> rc 2" "$rc" "2"

mkdir -p "$W/t3proj" "$W/t3data"
printf '#!/usr/bin/env bash\necho "Unrecognized flag: --unsettled in command t3 thread list"\nexit 1\n' > "$W/bin/t3-old"
chmod +x "$W/bin/t3-old"
python3 -I - "$W/t3data/statev2.sqlite" "$W/t3proj" "$KP" <<'PY'
import json, sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.executescript("""
CREATE TABLE projection_projects (project_id TEXT, workspace_root TEXT, deleted_at TEXT);
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, project_id TEXT, title TEXT, created_at TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT, thread_id TEXT, ordinal INTEGER, status TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, thread_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT, thread_id TEXT, run_id TEXT, type TEXT, status TEXT, payload_json TEXT);
""")
c.execute("INSERT INTO projection_projects VALUES ('p', ?, NULL)", (sys.argv[2],))
when = "2026-12-12T00:00:00.000Z"
for tid, payload in (("by-link", {"pullRequests": [{"repository": "o/r", "number": 20}]}),
                     ("by-path", {"worktreePath": "/x/feat+%s-2-b" % sys.argv[3].lower()}),
                     ("other-repo", {"pullRequests": [{"repository": "o/else", "number": 22}]})):
    c.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,NULL,NULL,?)",
              (tid, "p", "untitled", when, when, json.dumps(payload)))
c.commit()
PY
for n in 1 2 3; do
    printf '{"number":%s,"headRefName":"feat/%s-%s-x","isCrossRepository":false,"author":{"login":"a"},"url":"https://github.com/O/R/pull/%s"}\n' "$((n+19))" "$kp" "$n" "$((n+19))"
done | jq -cs . > "$OS_PRS"
rc=0; out=$(T3_SEND_BIN="$W/bin/t3-old" T3_SEND_PROJECT="$W/t3proj" T3_USERDATA="$W/t3data" run --t3 --chief chief-a 2>"$W/err") || rc=$?
check "t3 real thread list: rc 0" "$rc" "0"
not_contains "t3 real thread list: held by the linked pull request" "$out" "orphan pr 20 "
not_contains "t3 real thread list: held by the record's worktree path" "$out" "orphan pr 21 "
contains "t3 real thread list: a link in another repository holds nothing" "$out" "# orphan pr 22 no unsettled thread holds $KP-3"

if [ "$fails" -eq 0 ]; then echo "ALL OK"; exit 0; else echo "FAILURES: $fails"; exit 1; fi
