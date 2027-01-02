#!/usr/bin/env bash
# Promise: the tick's end-of-tick state DB hook spools one bounded observation per tick through observe.sh, drains it detached, and never changes the tick's printed bytes, exit status or deadline.
# Platform guard: the chief kit is Linux-only (flock, /proc/uptime, GNU stat); this suite exercises that platform.
# shellcheck disable=SC2015,SC2154,SC2059,SC2034,SC2010,SC2012,SC2016,SC2046,SC2089,SC2090,SC2123,SC2155,SC2174,SC2329
set -uo pipefail
tk_part=a
if [ "${1:-}" = --part ]; then
    case "${2:-}" in
        a|b|c) tk_part="$2" ;;
        *) echo "test-tick-state-db.sh: --part takes a, b or c" >&2; exit 2 ;;
    esac
    shift 2
fi

if [ "$(uname -s)" != Linux ]; then
    echo "SKIP - the tick state DB hook needs flock and /proc (Linux)"
    exit 0
fi
if [ "${BASH_VERSINFO[0]}" -lt 5 ]; then
    echo "SKIP - the suite reads EPOCHREALTIME and needs bash 5"
    exit 0
fi

SUITE_HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="${TK_TREE:-$(cd "$SUITE_HERE/../../.." && pwd)}"
BASE_SHA=b3135fe81b
# shellcheck source=../../lib/himmel-tmp.sh
. "$SRC/scripts/lib/himmel-tmp.sh"
# shellcheck source=../../lib/portable-time.sh
. "$SRC/scripts/lib/portable-time.sh"
SCR="$(himmel_tmp_mkdir tk8523)" || { echo "FAIL - himmel_tmp_mkdir"; exit 1; }
export TMPDIR="$SCR" LC_ALL=C
REAL_PGREP="$(command -v pgrep)"
# shellcheck source=tick-test-fixture.sh
. "$SUITE_HERE/tick-test-fixture.sh"
trap 'pkill -P $$ 2>/dev/null; rm -rf "$SCR"' EXIT

failed_rows=()
fail() {
    printf 'FAIL - %s\n' "$1"
    fails=$((fails + 1))
    failed_rows+=("${1//$'\n'/ }")
}

REAL_NODE="$(command -v node)"
ran_rows=" "
want_row() {
    local part=a
    if [ -n "${TK_ROWS:-}" ]; then
        case " $TK_ROWS " in *" $1 "*) ran_rows="$ran_rows$1 "; return 0 ;; *) return 1 ;; esac
    fi
    case "$1" in
        TK7|TK9|TK6|TK10) part=b ;;
        TK12|TK11|TK13|TK15|TK14) part=c ;;
    esac
    [ "$part" = "$tk_part" ]
}

export GH_REPO=o/n
export HIMMEL_STATE_DB_DIR="$W/db" TICKET_STATUS_STATE_DIR="$W/ts" HIMMEL_JIRA_MIRROR="$W/mirror"
DB="$HIMMEL_STATE_DB_DIR"
mkdir -p "$TICKET_STATUS_STATE_DIR"
unset INVOCATION_ID HIMMEL_STATE_NOW HIMMEL_STATE_MONO HIMMEL_STATE_TEST_PAUSE HIMMEL_STATE_TEST_FAULT HIMMEL_STATE_TEST_BUDGET

PRIM="$SCR/primary"
WT="$SCR/wt"
BASE="$SCR/base"
mkdir -p "$PRIM" "$BASE"
tar -C "$SRC" --exclude=node_modules -cf - scripts | tar -x -C "$PRIM"
git -C "$PRIM" init -q 2>/dev/null
git -C "$PRIM" remote add origin https://github.com/o/n.git
git -C "$PRIM" add -A >/dev/null 2>&1
git -C "$PRIM" -c user.name=t -c user.email=t@t.invalid -c commit.gpgsign=false commit -qm base >/dev/null 2>&1
git -C "$PRIM" worktree add -q "$WT" -b wt >/dev/null 2>&1
SUT="$WT/scripts/handover/chief-kit/tick.sh"
OBSERVE_REAL="$PRIM/scripts/state/observe.real.sh"
cp "$PRIM/scripts/state/observe.sh" "$OBSERVE_REAL" 2>/dev/null
HAVE_BASE=0
if git -C "${TK_GIT_REPO:-$SRC}" cat-file -e "$BASE_SHA^{commit}" 2>/dev/null; then
    git -C "${TK_GIT_REPO:-$SRC}" archive "$BASE_SHA" scripts | tar -x -C "$BASE" && HAVE_BASE=1
fi
edit_pinned_copy_like_tick() {
    sed -e '871s/"CLOUD", //; 871s/, "DESIGN")/)/' -e '451,459d' -e '2211s/ newest=""$/ newest="" last/' -e '2218s/\(.*"\$newest" \]\)/\1 \&\& [ -r "$newest" ]/' \
        -e '2219s/^    \(grep .* tail -n 1\) .*/    last="$(\1)" || return 1/' -e "2219a\\    [[ \$last == *'\"type\":\"continued-in\"'* ]]" \
        -e '2344s/FINDING) \(worker_[^|]*[^ |]\) | \(grep .* owes.\) .*/FINDING) hold_bullet="$(\1)" \&\& \2 <<< "$hold_bullet" \&\& hold_age=1 ;;/' \
        -e '2357,2359s/printf [^|]* | \(grep .*["'\'']\)/\1 <<< "$newest_bullet"/' -e '2358,2359s/  # pipefail-ok: .*//' \
        -e '2804,2811d' -e '3075,3080d' -e '3784s/leg_owner_keys/owner_keys/' -e '5175d' -e '5255d' -e 's/; `drift-brief.py [a-z]*` writes the worker brief for those rows//' \
        -e 's/^when the sweep outran its bound (/when a pull request could not be read or the sweep outran its bound (/' \
        -e '/^    case "\$cf_val" in /s/:,\._#-\]\*) ;;/:,._#-]*) crfirst_tail=" crfirst=?" ;;/' \
        -e "/^    re_none='no /s/(none|no)\\\\b|/(none|no)([^[:alnum:]_]|\$)|/" "$1"
}
edit_locks_like_tick() {
    cat > "$SCR/tk8-flock-source" <<'LOCK'
# shellcheck source=../../lib/flock.sh
. "$HERE/../../lib/flock.sh"
LOCK
    cat > "$SCR/tk8-realpath" <<'LOCK'
realpath_m() {
    realpath -m -- "$1" 2>/dev/null || python3 -I -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$1"  # gnu-ok: python3 is the fallback where realpath has no -m
}

LOCK
    sed -e "/^HERE=/r $SCR/tk8-flock-source" \
        -e 's/realpath -m "/realpath_m "/g' -e 's/ && flock -w / \&\& himmel_flock -w /' \
        -e 's/^\(    if \[ "$dbot_age" -ge "$dbot_gap" \]\) /\1 \&\& type -P flock setsid >\/dev\/null /' \
        -e 's/^\(        && command -v node >\/dev\/null 2>&1\) \(&& \[ -f "$HERE\/board.mjs" \]\)/\1 \&\& type -P flock setsid >\/dev\/null \2/' "$1" |
        awk -v add="$SCR/tk8-realpath" '/^pool_stale_file\(\) \{$/ { while ((getline l < add) > 0) print l } { print }'
}
edit_landed_like_tick() {
    cat > "$SCR/tk8-landed" <<'LANDED'
def landed(commit, limit):
    try:
        return int(subprocess.run(["bash", landed_at, repo, commit, str(int(limit))], capture_output=True, text=True, timeout=30).stdout)
    except (OSError, ValueError, subprocess.SubprocessError):
        return 0

LANDED
    cat > "$SCR/tk8-settled" <<'LANDED'
        if k and t <= anchor:
            settled = settled or landed(c, anchor) <= anchor
        if k and (t > anchor or not settled):
LANDED
    sed -e 's/ --pool-stale makes no gh call\. / --pool-stale asks GitHub only for pool-changed=, below. /' \
        -e 's/^`\[<target>\]`, committed after /`[<target>]`, that reached main (scripts\/lib\/landed-at.sh, which asks GitHub where the commit'"'"'s own time is too early to tell, and keeps the answer) after /' \
        -e 's/ holds, project = sys.argv\[1:9\]$/ holds, project, landed_at = sys.argv[1:10]/' \
        -e 's/^log = merges(min(anchors)) /log = merges(min(anchors) - 86400) /' -e 's/^    hits = \[\]$/    hits, settled = [], False/' \
        -e 's/^    pool_stale "$DOC" .*"$(jira_project_key)"$/& "$HERE\/..\/..\/lib\/landed-at.sh"/' "$1" |
        awk -v add="$SCR/tk8-landed" -v test="$SCR/tk8-settled" '/^def merges\(since\):$/ { while ((getline l < add) > 0) print l } /^        if t > anchor and k:$/ { while ((getline l < test) > 0) print l; next } { print }'
}
BASE_SUT="$BASE/scripts/handover/chief-kit/tick.sh"
if [ "$HAVE_BASE" = 1 ]; then
    edit_pinned_copy_like_tick "$BASE_SUT" > "$BASE_SUT.edited" && cat "$BASE_SUT.edited" > "$BASE_SUT" || { echo "FAIL - TK8 the pinned copy took no edits"; exit 1; }
    sed -n '/^tick_title_index() {$/,/^}$/p' "$WT/scripts/handover/chief-kit/tick.sh" > "$BASE_SUT.title"
    awk -v repl="$BASE_SUT.title" '/^tick_title_index\(\) \{$/ { while ((getline l < repl) > 0) print l; skip = 1; next } skip { if ($0 == "}") skip = 0; next } { print }' "$BASE_SUT" > "$BASE_SUT.spliced" && [ -s "$BASE_SUT.title" ] && cat "$BASE_SUT.spliced" > "$BASE_SUT" || { echo "FAIL - TK8 base splice found no tick_title_index function"; exit 1; }
    for range in '/^doctor=<id>/,/^$/' '/^doctor_tail=""$/,/^fi$/'; do
        sed -n "${range}p" "$SUT" > "$BASE_SUT.doctor"
        [ -s "$BASE_SUT.doctor" ] && sed -e "${range%%,*}{" -e "r $BASE_SUT.doctor" -e '}' -e "${range}d" "$BASE_SUT" > "$BASE_SUT.spliced" && cat "$BASE_SUT.spliced" > "$BASE_SUT" || { echo "FAIL - TK8 the pinned copy took no doctor part"; exit 1; }
    done
    { sed -n 1p "$BASE_SUT"; echo "# shellcheck shell=bash extended-analysis=false"; sed -n '2,$p' "$BASE_SUT"; } > "$BASE_SUT.directive" && cat "$BASE_SUT.directive" > "$BASE_SUT"
    edit_locks_like_tick "$BASE_SUT" > "$BASE_SUT.locks" && cat "$BASE_SUT.locks" > "$BASE_SUT" || { echo "FAIL - TK8 the pinned copy took no lock edits"; exit 1; }
    edit_landed_like_tick "$BASE_SUT" > "$BASE_SUT.landed" && cat "$BASE_SUT.landed" > "$BASE_SUT" || { echo "FAIL - TK8 the pinned copy took no landed-at edits"; exit 1; }
    sed -e '/^busedge_tail=""$/,/^fi$/d' -e '/^    \[ -z "\$busedge_tail" \]/d' -e 's/\$busedge_tail//' "$BASE_SUT" > "$BASE_SUT.nobus" && cat "$BASE_SUT.nobus" > "$BASE_SUT"
    sed -e '/^wakerstate_tail=""$/,/^fi$/d' -e '/^    \[ -z "\$wakerstate_tail" \]/d' -e 's/\$wakerstate_tail//' \
        -e '/^        if \[ -f "\$root\/inbox\/\.cursor\/\$inbox_name" \]; then$/,/^        else$/d' \
        -e '/^            tick_read_text cursor "\$inbox_file\.cursor"/,/^        fi$/{/^        fi$/d;s/^    //;}' \
        -e 's/"\$((10#\$cursor))"/"$cursor"/' -e 's/\$((10#\$cursor + 1))/$((cursor + 1))/' "$BASE_SUT" > "$BASE_SUT.nohook" && cat "$BASE_SUT.nohook" > "$BASE_SUT"
    awk 'NR == FNR { now[$0] = 1; next }
        $0 in now || !/swallow-ok:/ { print; next }
        {
            old = $0
            sub(/[ \t]*[#;][ \t]*swallow-ok:.*$/, "")
            sub(/[$][{]TMPDIR:-[^}]*[}]\/himmel-chain-links/, "${TMPDIR:-$(dirname \"$(mktemp -u -t himmel.XXXXXX)\")}/himmel-chain-links")
            if ($0 == "") next
            print ($0 in now) ? $0 : old
        }' "$SUT" "$BASE_SUT" > "$BASE_SUT.unmarked" && cat "$BASE_SUT.unmarked" > "$BASE_SUT"
fi

GHLOG="$W/gh.calls"
mv "$W/bin/gh" "$W/bin/gh.fixture"
cat > "$W/bin/gh" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = pr ] && [ "${2:-}" = list ]; then
    printf '%s\n' "$(date +%s.%N)" >> "$GH_CALL_LOG"
    [ -z "${GH_PR_HOOK:-}" ] || "$GH_PR_HOOK"
fi
exec "$(dirname "$0")/gh.fixture" "$@"
STUB
chmod +x "$W/bin/gh"
export GH_CALL_LOG="$GHLOG"
: > "$GHLOG"
HEX40=$(printf 'a%.0s' $(seq 40))
pr_row() { printf '%s\tfeat/%s\tfalse\tme\tfalse\t2026-12-01T09:00:00Z\t0\t%s\t2026-11-30T09:00:00Z\t\n' "$1" "$2" "$HEX40"; }
export STUB_PR_ROWS="$(pr_row 12 a | sed 's/\t/\\t/g; s/$/\\n/')"
DOC="$W/handover/chief.md"
printf '%s\n' '# chief' '## Live state' 'queue:' '## Next' 'x' > "$DOC"
export DOC

st() { "$REAL_NODE" "$SRC/scripts/state/himmel-state.mjs" "$@"; }
q() {
    SQL="$1" DBFILE="$DB/himmel-state.db" "$REAL_NODE" --no-warnings -e '
const { DatabaseSync } = require("node:sqlite");
const db = new DatabaseSync(process.env.DBFILE, { readOnly: true });
db.exec("PRAGMA busy_timeout = 5000");
for (const r of db.prepare(process.env.SQL).all()) console.log(Object.values(r).join("|"));' 2>/dev/null
}
ago() { date -u -d "-$1 sec" +%Y-%m-%dT%H:%M:%S.000Z; }
same() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi; }
ok() { if [ "$2" = 1 ]; then pass "$1"; else fail "$1"; fi; }
upcs() { local u; read -r u _ </proc/uptime; echo "$((10#${u/./}))"; }
nowms() { local us="${EPOCHREALTIME/./}"; echo "${us%???}"; }

fresh_db() {
    rm -rf "$DB"
    HIMMEL_STATE_NOW="$(ago 120)" st enable >/dev/null 2>&1
    HIMMEL_STATE_NOW="$(ago 100)" st ingest >/dev/null 2>&1
}
set_observe() {
    local f="$PRIM/scripts/state/observe.sh"
    case "$1" in
        real) cp "$OBSERVE_REAL" "$f" ;;
        sleep10) printf '#!/usr/bin/env bash\n%s\nsleep 10\n' "$MARK_CMD" > "$f" ;;
        exit1) printf '#!/usr/bin/env bash\n%s\nexit 1\n' "$MARK_CMD" > "$f" ;;
        marker) { printf '#!/usr/bin/env bash\n%s\nexec bash %q "$@"\n' "$MARK_CMD" "$OBSERVE_REAL"; } > "$f" ;;
        term-deaf) printf '#!/usr/bin/env bash\n%s\ntrap "" TERM\nsleep 30\n' "$MARK_CMD" > "$f" ;;
    esac
}
# shellcheck disable=SC2016
MARK_CMD='{ printf "%s %s %s\n" "$(stat -c %s "$TK_OUT" 2>/dev/null)" "$(stat -c %s "$TK_ERR" 2>/dev/null)" "$EPOCHREALTIME"; } > "$TK_MARK"'  # gnu-ok: the chief kit is Linux-only
export MARK_CMD

run_tick() {
    local pre="$1" sut="${2:-$SUT}" t0 t1
    export TK_OUT="$pre.out" TK_ERR="$pre.err" TK_MARK="$pre.mark"
    rm -f "$pre.mark"
    t0="$EPOCHREALTIME"
    bash "$sut" >"$pre.out" 2>"$pre.err"
    echo "$?" > "$pre.rc"
    t1="$EPOCHREALTIME"
    echo "$t0 $t1" > "$pre.times"
}
qhas() { [ -n "$(q "$1")" ]; }
wait_for() { local n="$1" i=0; shift; while [ "$i" -lt $((n * 20)) ]; do "$@" && return 0; sleep 0.05; i=$((i + 1)); done; return 1; }
settled() {
    ! "$REAL_PGREP" -f "$DB/drain.lock" >/dev/null 2>&1 && ! "$REAL_PGREP" -f "_ $DB " >/dev/null 2>&1 && ! "$REAL_PGREP" -f "himmel-state.mjs ingest" >/dev/null 2>&1
}

wrapper_gone() { ! "$REAL_PGREP" -f "_ $DB " >/dev/null 2>&1; }
drained() { sleep 0.7; wait_for 60 settled; }
hook_elapsed_ok() {
    local start end
    read -r _ _ start < "$1.mark" || return 1
    read -r _ end < "$1.times" || return 1
    awk -v start="$start" -v end="$end" 'BEGIN { exit !(end >= start && end - start <= 3.5) }'
}
streams_final_equal() {
    local pre="$1" s1 s2
    [ -f "$pre.mark" ] || return 1
    read -r s1 s2 _ < "$pre.mark"
    [ "$s1" = "$(stat -c %s "$pre.out")" ] && [ "$s2" = "$(stat -c %s "$pre.err")" ]  # gnu-ok: the chief kit is Linux-only
}
hook_started_ms() { local t; read -r _ _ t < "$1.mark"; t="${t/./}"; echo "${t%???}"; }

if want_row TK1; then
    echo "# TK1 enabled and healthy, the real detached path"
    fresh_db
    set_observe marker
    mkdir -p "$W/cap"; rm -f "$W/cap/"* 2>/dev/null
    mkdir -p "$W/capbin"
    printf '#!/usr/bin/env bash\ncp -a "%s"/spool/*.obs "%s/cap/" 2>/dev/null\nexec "%s" "$@"\n' "$DB" "$W" "$REAL_NODE" > "$W/capbin/node"
    chmod +x "$W/capbin/node"
    : > "$GHLOG"
    t_before="$(nowms)"
    OLDPATH="$PATH"; PATH="$W/capbin:$PATH"
    run_tick "$W/tk1"
    PATH="$OLDPATH"
    wait_for 40 qhas "SELECT 1 FROM ingest_obs WHERE phase='assessed' AND scope LIKE 'queue:%'"
    t_after="$(nowms)"
    e="$(ls -d "$W/cap/"*.obs 2>/dev/null | head -n 1)"
    if [ -n "$e" ]; then
        m="$(cat "$e/meta.json")"
        lo="$(sed -n 's/.*"lo":\([0-9]*\),.*/\1/p' <<<"$m")"; hi="$(sed -n 's/.*"hi":\([0-9]*\),.*/\1/p' <<<"$m")"
        m0="$(sed -n 's/.*"mono0":\([0-9]*\),.*/\1/p' <<<"$m")"; m1="$(sed -n 's/.*"mono1":\([0-9]*\),.*/\1/p' <<<"$m")"
        same 'TK1 lo = hi - (mono1 - mono0) - 1 s' "$lo" "$((hi - (m1 - m0) * 10 - 1000))"
        read -r ts0 ts1 < "$W/tk1.times"
        ts0ms="${ts0/./}"; ts0ms="${ts0ms%???}"
        ok 'TK1 lo is at or before the tick start' "$([ "$lo" -le "$ts0ms" ] && echo 1 || echo 0)"
        ok "TK1 hi is at or after the hook's start" "$([ "$hi" -ge "$(hook_started_ms "$W/tk1")" ] && echo 1 || echo 0)"
    else
        fail 'TK1 a spooled entry was captured at the drain'
    fi
    same 'TK1 prs:o/n read complete' "$(st status --json | "$REAL_NODE" -e 'const s=JSON.parse(require("fs").readFileSync(0));console.log(s.sources["prs:o/n"]?.complete)')" true
    same 'TK1 queue:<doc> read complete' "$(st status --json | "$REAL_NODE" -e 'const s=JSON.parse(require("fs").readFileSync(0));console.log(s.sources["queue:'"$DOC"'"]?.complete)')" true
    same 'TK1 class (a) assessed with no manual ingest' "$(q "SELECT phase FROM ingest_obs WHERE scope='queue:$DOC' ORDER BY lo DESC LIMIT 1")" assessed
    same 'TK1 exactly one pr list call' "$(wc -l < "$GHLOG")" 1
fi

if want_row TK2; then
    echo "# TK2 the hook never changes the tick's streams or status, and costs at most 3.5 s"
    NONODE="$W/nonode"
    mkdir -p "$NONODE"
    IFS=: read -r -a pdirs <<<"$PATH"
    for d in "${pdirs[@]}"; do
        [ -d "$d" ] && [ "$d" != "$W/bin" ] && [ "$d" != "${HIMMEL_SUITE_SHIM_DIR:-}" ] || continue
        for f in "$d"/*; do [ -x "$f" ] && [ "${f##*/}" != node ] && [ ! -e "$NONODE/${f##*/}" ] && ln -s "$f" "$NONODE/${f##*/}"; done
    done
    run_case() {
        local name="$1" kind="$2" pth="${3:-$PATH}" op="$PATH"
        set_observe "$kind"
        PATH="$pth"; run_tick "$W/tk2-$name"; PATH="$op"
    }
    : > "$GHLOG"
    rm -rf "$DB"
    run_case ref marker
    ref_rc="$(cat "$W/tk2-ref.rc")"
    ok 'TK2 no DB: no state root is created' "$([ ! -e "$DB" ] && echo 1 || echo 0)"
    run_case refnonode marker "$W/nonode:$W/bin"
    refnn_rc="$(cat "$W/tk2-refnonode.rc")"
    check_case() {
        local n="$1"
        ok "TK2 $n: the hook ran and both streams were final at its first action" "$(streams_final_equal "$W/tk2-$n" && echo 1 || echo 0)"
        same "TK2 $n: exit status equals the no-DB run" "$(cat "$W/tk2-$n.rc")" "$2"
        hook_elapsed_ok "$W/tk2-$n" && pass "TK2 $n: exit within 3.5 s of hook entry" || fail "TK2 $n: hook exceeded 3.5 s or did not start"
    }
    fresh_db
    run_case enabled marker; check_case enabled "$ref_rc"
    drained
    fresh_db
    holder_ready="$W/holder.ready"; rm -f "$holder_ready"
    DBFILE="$DB/himmel-state.db" READY="$holder_ready" "$REAL_NODE" --no-warnings -e '
const { DatabaseSync } = require("node:sqlite");
const db = new DatabaseSync(process.env.DBFILE);
db.exec("BEGIN IMMEDIATE");
require("fs").writeFileSync(process.env.READY, "1");
setTimeout(() => {}, 25000);' &
    holder=$!
    wait_for 10 test -f "$holder_ready"
    ok 'TK2 locked: the lock holder holds the write lock before the tick runs' "$([ -f "$holder_ready" ] && echo 1 || echo 0)"  # vacuous-path-ok: the holder writes the marker only after BEGIN IMMEDIATE
    run_case locked marker; check_case locked "$ref_rc"
    kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
    drained
    fresh_db
    run_case sleep10 sleep10; check_case sleep10 "$ref_rc"
    run_case exit1 exit1; check_case exit1 "$ref_rc"
    run_case nonode marker "$W/nonode:$W/bin"; check_case nonode "$refnn_rc"
    drained
    fresh_db
    st disable >/dev/null 2>&1
    before="$(ls "$DB/spool" | tr '\n' ' ')|$(q 'SELECT count(*) FROM events')|$(q 'SELECT count(*) FROM ingest_runs')|$(q 'SELECT count(*) FROM ingest_obs')"
    run_case disabled marker; check_case disabled "$ref_rc"
    wait_for 10 wrapper_gone || fail 'TK2 disabled wrapper did not exit'
    after="$(ls "$DB/spool" | tr '\n' ' ')|$(q 'SELECT count(*) FROM events')|$(q 'SELECT count(*) FROM ingest_runs')|$(q 'SELECT count(*) FROM ingest_obs')"
    same 'TK2 disabled: spool listing, events, ingest_runs and ingest_obs are unchanged' "$after" "$before"
    st enable >/dev/null 2>&1
    HIMMEL_STATE_NOW="$(ago 100)" st ingest >/dev/null 2>&1
    run_case after-enable marker
    wait_for 40 qhas "SELECT 1 FROM ingest_obs WHERE phase='assessed' AND scope LIKE 'queue:%'"
    ok 'TK2 enable then one more tick: its observation is applied through the detached drain' "$([ -n "$(q "SELECT 1 FROM ingest_obs WHERE phase='assessed'")" ] && echo 1 || echo 0)"  # vacuous-path-ok: PATH was restored before this assertion
    drained
    set_observe real
fi

tk8_blocks() {
    cat > "$SCR/tk8-livestate" <<'LIVESTATE'
    livestate_bytes="$(export LC_ALL=C; awk '$0 == "## Live state" { f = 1; n = length($0) + 1; next } f && /^## / { exit } f { n += length($0) + 1 } END { print n + 0 }' "$console_doc")"
LIVESTATE
    cat > "$SCR/tk8-blk1" <<'BLK1'
untracked=<n>[?] is the count of `# orphan session|pr|finished <...>` lines of orphan-scan.sh (a live
session or open PR the fleet manifest does not list, or a live worker whose PR merged), printed one per
line beside the ACTION lines. When TICK_ORPHAN_CMD names orphan-scan.sh (chief-wait.sh sets it; unset means off)
the tick runs `$TICK_ORPHAN_CMD --fleet $WORKERS_FROM --self $HIMMEL_CONSOLE_NAME` each wake, bounded by
tick_bound 30 s, only with --workers-from and only while TICK_DOCTOR_TTL_MIN is above 0. `?` after the count means the scan was incomplete (exit 3 or a timeout): the
lines shown are what could be read. `untracked=!` means the scan refused (exit 2, a usage or config fault) and printed nothing. Absent when the scan is off or found nothing. chief-wait.sh wakes once
per new line, clears its saved set when the field is absent and keeps it on `?` and on `!`.

BLK1
    cat > "$SCR/tk8-blk2" <<'BLK2'
untracked_summary=""
untracked_lines=""
untracked_cmd="${TICK_ORPHAN_CMD:-}"
if [ "$doctor_ttl" -gt 0 ] && [ -n "$untracked_cmd" ] && [ -n "$WORKERS_FROM" ] && [ -r "$WORKERS_FROM" ] && [ -f "$untracked_cmd" ] && command -v jq >/dev/null 2>&1; then
    untracked_rc=0
    # swallow-ok: the rc is kept; 0 is a complete scan, 2 a usage refusal that prints nothing, any other rc a partial one
    untracked_out="$(timeout -k 2 "$(tick_bound 30)" bash "$untracked_cmd" --fleet "$WORKERS_FROM" ${HIMMEL_CONSOLE_NAME:+--self "$HIMMEL_CONSOLE_NAME"} --repo "$REPO" </dev/null 2>/dev/null)" || untracked_rc=$?  # gnu-ok: console kit is Linux-only
    if [ "$untracked_rc" -eq 2 ]; then
        untracked_summary="!"
    else
        untracked_lines="$(printf '%s\n' "$untracked_out" | grep '^# orphan ')" || untracked_lines=""
        untracked_n=0
        [ -z "$untracked_lines" ] || untracked_n="$(printf '%s\n' "$untracked_lines" | wc -l | tr -d ' ')"
        [ "$untracked_n" -eq 0 ] || untracked_summary="$untracked_n"
        [ "$untracked_rc" -eq 0 ] || untracked_summary="$untracked_n?"
    fi
fi
BLK2
    cat > "$SCR/tk8-blk3" <<'BLK3'
close_summary=""
overdue_summary=""
if [ -d "$nd_mirror" ] && command -v python3 >/dev/null 2>&1; then
    close_rc=0
    close_summary="$(printf '%s\n' "$pr_out" | CT_MIRROR="$nd_mirror" CT_OWNERS="$owner_keys" CT_GIT="${NEXT_DISPATCH_GIT_DIR:-$REPO}" CT_REF="${NEXT_DISPATCH_MAIN_REF:-origin/main}" timeout -k 2 "$(tick_bound 30)" python3 -I -c '
import json, os, re, subprocess, sys
owners = set(os.environ["CT_OWNERS"].split())
for row in sys.stdin:
    cols = row.split("\t")
    if len(cols) > 1:
        owners.update(k.upper() for k in re.findall(r"[A-Za-z][A-Za-z0-9]*-[0-9]+", cols[1]))
log = subprocess.run(["git", "-C", os.environ["CT_GIT"], "log", os.environ["CT_REF"], "--format=%s"], capture_output=True, text=True, errors="replace", check=True)
stalled = 0
for key in set(re.findall(r"\[([A-Z][A-Z0-9]*-[0-9]+)\]", log.stdout)) - owners:
    try:
        head = open(os.path.join(os.environ["CT_MIRROR"], key + ".md"), encoding="utf-8").read(512)
    except FileNotFoundError:
        continue
    field = {k: json.loads(v) for k, v in re.findall(r"^(type|status): (.*)$", head.split("\n---")[0], re.M)}
    if str(field.get("status", "")).strip().lower() == "in progress" and field.get("type") not in ("Epic", "Sub-task"):
        stalled += 1
print(stalled)
' 2>/dev/null)" || close_rc=$?  # gnu-ok: console kit is Linux-only
    if [ -n "${pr_read_failed:-}" ] || [ "$close_rc" -ne 0 ]; then close_summary='?'; fi
fi
if [ -n "$console_doc" ] && command -v jq >/dev/null 2>&1; then
    if ! overdue_rows="$(bash "$HERE/owe.sh" list --bucket "${console_doc%/*}" --json 2>/dev/null)" ||
        ! overdue_summary="$(printf '%s\n' "$overdue_rows" | jq -e '[.[] | select((.kind == "proof" and ((.action // "") == "")) or (.kind == "step" and .actor == "proof"))] | length' 2>/dev/null)"; then  # swallow-ok: a failed count sets overdue_summary to ?
        overdue_summary='?'
    fi
fi

BLK3
    cat > "$SCR/tk8-blk4" <<'BLK4'
close-tracks=<n> and overdue-proofs=<n> follow open= and are advisory: neither is in chief-wait's action key
(wake-rules.tsv), so a count moving wakes no one. Compact line only;
--verbose omits them. Both read local data only: no Jira call, no gh call.
close-tracks counts In Progress tickets (not Epic, not Sub-task) that a main commit subject cites as [KEY] and that
no live worker or open PR branch owns, read from the Jira mirror, the commit subjects of
NEXT_DISPATCH_MAIN_REF (default origin/main) in NEXT_DISPATCH_GIT_DIR (default REPO) and the tick's own PR list. It is a lower bound on
the close-track total next-dispatchable.sh prints: that script also finds merged work through gh and PR bodies,
which the tick never reads. Run next-dispatchable.sh for the rows; this count says how many to look at.
overdue-proofs is the compatibility name for all open proofs (plain proof or proof-owned step) from owe.sh list;
it too is a lower bound on the overdue-proof total next-dispatchable.sh prints, which also reads PR-body proofs.
Absent: close-tracks with no Jira mirror (overdue-proofs with no console document). 0 is a real zero, always
printed. ? means the source could not be read (unread PR list, unreadable main ref, a cited mirror ticket or the
ledger failing), never zero; close-tracks=? also covers the deadline cutting the read.

BLK4
    sed -n '/^dev=<count>/,+2p' "$SUT" > "$SCR/tk8-dev-help"
    sed -n '/^dev_summary="" dev_hot=""$/,/^$/p' "$SUT" > "$SCR/tk8-dev-scan"
    sed -n '/^    \[ -z "\$dev_summary" \]/,+1p' "$SUT" > "$SCR/tk8-dev-verbose"
    sed -n '/^    compact_field dev /,+1p' "$SUT" > "$SCR/tk8-dev-compact"
    same 'TK8 exact deviation additions' "$(cat "$SCR"/tk8-dev-{help,scan,verbose,compact} | sha256sum | cut -d' ' -f1)" \
        990060b3a9c994e0c9c575c14a329d76e70ff9f3187634e77886055b35567560
    same 'TK8 exact armed-refused additions' "$(tk8_armref_sum "$SUT" "$SCR/tk8-armref")" "$TK8_ARMREF_PIN"
    sed -n '/^hold-released=<released>/,/^$/p' "$SUT" > "$SCR/tk8-hr-help"
    sed -n '/^holdrel_tail=""$/,/^$/p' "$SUT" > "$SCR/tk8-hr-scan"
    sed -n '/^    \[ -z "\$holdrel_tail" \]/p' "$SUT" > "$SCR/tk8-hr-verbose"
    sed -n '/^    parked_tail="\$parked_tail\$holdrel_tail"$/p' "$SUT" > "$SCR/tk8-hr-parked"
    same 'TK8 exact hold-release additions' "$(cat "$SCR"/tk8-hr-{help,scan,verbose,parked} | sha256sum | cut -d' ' -f1)" \
        265b6dd7c826c9c21bdd170384a2338a15de3ca471856d10557293bc35c8bbee
    same 'TK8 exact api-credit additions' "$(tk8_apicredit_sum "$SUT" "$SCR/tk8-ac")" \
        a4880accf73136677bc1ca7d60061711d4907ad152059d34181fed3aaf66aeb6
    tk8_pool_blocks
}
tk8_apicredit_sum() {
    sed -n '/^api-credit <account>: /,/^$/p' "$1" > "$2-help"
    sed -n "/^api_credit_lines=''\$/,/^\$/p" "$1" > "$2-scan"
    sed -n '/^    printf .OpenRouter: /{n;p;}' "$1" > "$2-verbose"
    sed -n '/\$alertfail_tail\$armref_tail\$slotage_tail/{n;p;}' "$1" > "$2-compact"
    cat "$2"-{help,scan,verbose,compact} | sha256sum | cut -d' ' -f1
}
tk8_background_blocks() {
    cat > "$SCR/tk8-bg13.new" <<'POOL'
tick_bg_run() {
    local base="$1" out last rc=0 lost=""
    shift
    out="$(mktemp "$base.out.XXXXXX")" || out=""
    "$@" >>"${out:-$base.log}" 2>&1 || rc=$?
    if [ -z "$out" ]; then
        last="no file of its own for the output, see the log"
    else
        last="$(tail -n 1 "$out" | tr -d '\000-\037' | cut -c1-200)"
        if cat "$out" >>"$base.log"; then
            rm -f "$out"
        else
            lost=1 last="log copy failed, output kept in $out"
        fi
    fi
    [ "$rc" -ne 0 ] || [ -n "$lost" ] || return 0
    printf '%s %s\n' "$rc" "$last" >"$base.failing.$$" && mv -f "$base.failing.$$" "$base.failed.$(date +%s.%N).$(printf %07d "$$")"
}
tick_bg_sh="$(declare -f tick_bg_run); tick_bg_run \"\$@\""
tick_bg_warn() {
    local f c line i shown=0 older=0
    local -a recs=()
    for f in "$2".failed.*; do [ ! -e "$f" ] || recs+=("$f"); done
    for ((i = ${#recs[@]} - 1; i >= 0; i--)); do
        f="${recs[i]}"
        c="$2.claimed.$$.${f##*.failed.}"
        mv "$f" "$c" 2>/dev/null || continue
        if [ "$shown" -lt 3 ]; then
            line="$(<"$c")"  # read-sink-ok: a record this tick just claimed in its own state folder
            printf 'WARN %s failed: exit %s: %s (log: %s)\n' "$1" "${line%% *}" "${line#* }" "$2.log"
            shown=$((shown + 1))
        else
            older=$((older + 1))
        fi
        if [ "$((shown + older))" -eq 1 ]; then mv -f "$c" "$2.reported"; else rm -f "$c"; fi
    done
    [ "$older" -eq 0 ] || printf 'WARN %s failed: %s older failures not shown (log: %s)\n' "$1" "$older" "$2.log"
}

tick_now_s() {
POOL
    cat > "$SCR/tk8-bg13.old" <<'POOL'
tick_now_s() {
POOL
    cat > "$SCR/tk8-bg14.new" <<'POOL'
$TICK_STATE_DIR/tick-rm-run.log, which fills when a run ends: until then the output is in a tick-rm-run.out.* file of the run's
own, which stays there if the run is killed with its wrapper or the copy into the log fails. A run that exits non-zero, or whose
copy fails, leaves its own tick-rm-run.failed.<epoch>.<pid> (exit
code and last output line) beside it; the next tick without --emit-fp and without TICK_BOARD_RENDER=1 (the waiter and the board drop
such lines) prints `WARN release rm-run failed: ...` for each of the newest 3, counts the older ones in one more line and
puts all of them away as tick-rm-run.reported, which keeps one. A tick renames a record to tick-rm-run.claimed.<its pid>...
before it reads it; if it dies before the print, that file stays and no later tick reads it. Env seams: TICK_RMQ_PROBE
POOL
    cat > "$SCR/tk8-bg14.old" <<'POOL'
$TICK_STATE_DIR/tick-rm-run.log. Env seams: TICK_RMQ_PROBE
POOL
    cat > "$SCR/tk8-bg15.new" <<'POOL'
chief-wait's action key; no alert, no wake. repair-run.log fills when a run ends (a repair-run.out.* file until then). A repair
run that exits non-zero, or whose output cannot be copied into that log, leaves repair-run.failed.<epoch>.<pid> beside it. A tick reads those of every release folder
under the state root, also when the doc says `release: none`, and prints them as `WARN release repair <R> failed: ...`,
<R> the folder, the way rm-run's are.
POOL
    cat > "$SCR/tk8-bg15.old" <<'POOL'
chief-wait's action key; no alert, no wake.
POOL
    cat > "$SCR/tk8-bg16.new" <<'POOL'
"${rm_launcher[@]}" bash -c "$tick_bg_sh" _ "$rm_dir/tick-rm-run" bash "$TICK_RMRUN_PROBE" release rm-run "$rm_rel" </dev/null >/dev/null
POOL
    cat > "$SCR/tk8-bg16.old" <<'POOL'
"${rm_launcher[@]}" bash "$TICK_RMRUN_PROBE" release rm-run "$rm_rel" </dev/null >>"$rm_dir/tick-rm-run.log"
POOL
    cat > "$SCR/tk8-bg17.new" <<'POOL'
"${rm_launcher[@]}" bash -c "$tick_bg_sh" _ "$rm_dir/tick-rm-run" node "$rm_cli" release rm-run "$rm_rel" </dev/null >/dev/null
POOL
    cat > "$SCR/tk8-bg17.old" <<'POOL'
"${rm_launcher[@]}" node "$rm_cli" release rm-run "$rm_rel" </dev/null >>"$rm_dir/tick-rm-run.log"
POOL
    cat > "$SCR/tk8-bg18.new" <<'POOL'
"${rp_launcher[@]}" bash -c "$tick_bg_sh" _ "$rp_dir/repair-run" bash "$TICK_REPAIR_PROBE" release repair "$rm_rel" --apply --repo "$rp_slug" </dev/null >/dev/null
POOL
    cat > "$SCR/tk8-bg18.old" <<'POOL'
"${rp_launcher[@]}" bash "$TICK_REPAIR_PROBE" release repair "$rm_rel" --apply --repo "$rp_slug" </dev/null >>"$rp_dir/repair-run.log"
POOL
    cat > "$SCR/tk8-bg19.new" <<'POOL'
"${rp_launcher[@]}" bash -c "$tick_bg_sh" _ "$rp_dir/repair-run" node "$rp_cli" release repair "$rm_rel" --apply --repo "$rp_slug" </dev/null >/dev/null
POOL
    cat > "$SCR/tk8-bg19.old" <<'POOL'
"${rp_launcher[@]}" node "$rp_cli" release repair "$rm_rel" --apply --repo "$rp_slug" </dev/null >>"$rp_dir/repair-run.log"
POOL
    cat > "$SCR/tk8-bg20.new" <<'POOL'
if [ "$emit_fp" -eq 0 ] && [ "${TICK_BOARD_RENDER:-0}" != 1 ]; then
    tick_bg_warn 'release rm-run' "${TICK_STATE_DIR:-${HOME:-/nonexistent}/.himmel/state}/tick-rm-run"
    [ -n "${rm_root+x}" ] || tick_release_root
    if [ -n "$rm_root" ]; then
        for rm_old in "$rm_root"/*/; do
            rm_old="${rm_old%/}"
            tick_bg_warn "release repair ${rm_old##*/}" "$rm_old/repair-run"
        done
    fi
fi
[ -z "$held_hi_lines" ]
POOL
    cat > "$SCR/tk8-bg20.old" <<'POOL'
[ -z "$held_hi_lines" ]
POOL
    cat > "$SCR/tk8-bg21.new" <<'POOL'
            tick_release_root
POOL
    cat > "$SCR/tk8-bg21.old" <<'POOL'
            rm_root="${HIMMEL_RELEASE_STATE_DIR:-}"
            if [ -z "$rm_root" ] && [ -n "$rm_anchor" ] && [ -n "${USER_SLUG:-}" ]; then
                rm_repo="${rm_anchor%/.git}"
                rm_handover="$(cd "$rm_repo" && handover_root 2>/dev/null)" || rm_handover=""  # swallow-ok: unreadable primary root leaves declaration discovery unavailable
                [ -z "$rm_handover" ] || rm_root="$rm_handover/$USER_SLUG/${rm_repo##*/}/release"
            fi
POOL
    cat > "$SCR/tk8-bg22.new" <<'POOL'
tick_release_root() {
    rm_root="${HIMMEL_RELEASE_STATE_DIR:-}"
    if [ -z "$rm_root" ] && [ -n "$rm_anchor" ] && [ -n "${USER_SLUG:-}" ]; then
        rm_repo="${rm_anchor%/.git}"
        rm_handover="$(cd "$rm_repo" && handover_root 2>/dev/null)" || rm_handover=""  # swallow-ok: unreadable primary root leaves declaration discovery unavailable
        [ -z "$rm_handover" ] || rm_root="$rm_handover/$USER_SLUG/${rm_repo##*/}/release"
    fi
}

usage() {
POOL
    cat > "$SCR/tk8-bg22.old" <<'POOL'
usage() {
POOL
}
tk8_pool_blocks() {
    tk8_background_blocks
    printf '%s\n' 'reason paused, timeout, snapshot-stale, no-snapshot,' > "$SCR/tk8-pool1.new"
    printf '%s\n' 'reason paused, snapshot-stale, no-snapshot,' > "$SCR/tk8-pool1.old"
    cat > "$SCR/tk8-pool2.new" <<'POOL'
included in dispositioned. The refresh runs under a 300 s cap and hands
next-dispatchable.sh NEXT_DISPATCH_DEADLINE=270 (a smaller non-zero caller value wins),
so a slow pass cuts itself and writes its `# gh-stall` rows. A pass the cap still kills writes
one `# pool-timeout POOL-TIMEOUT` row and a `timeout` fingerprint, so the next tick past
TICK_POOL_MIN_SECS retries; the queue head reads
unavailable timeout and pool= reads ?. Exit 124 or 137 reads as the cap, so an outside SIGKILL
does too. A listed row or unexplained drop is not a decision.
POOL
    printf '%s\n' 'included in dispositioned. A listed row or unexplained drop is not a decision.' > "$SCR/tk8-pool2.old"
    cat > "$SCR/tk8-pool3.new" <<'POOL'
        pd_script='cc="${2%.rows}.closecand"; nd=${NEXT_DISPATCH_DEADLINE:-}; case "$nd" in ""|*[!0-9]*) nd=270 ;; *) [ "$nd" -gt 0 ] && [ "$nd" -lt 270 ] || nd=270 ;; esac; NEXT_DISPATCH_DEADLINE=$nd timeout -k 2 300 bash "$1" "${@:7}" >"$2.$$" 2>/dev/null; rc=$?; if [ "$rc" -eq 0 ] && rm -f "$cc" && mv -f "$2.$$" "$2"; then printf "%s\n" "$3" >"${2%.rows}.fp"; timeout -k 2 60 python3 -I -c "$4" "$2" "$5" "$6" >"$cc.$$" 2>/dev/null && mv -f "$cc.$$" "$cc"; rm -f "$cc.$$"; elif [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then rm -f "$cc"; printf "# pool-timeout POOL-TIMEOUT next-dispatchable ran past cap=300s nothing-was-judged %s\n" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$2.$$" && mv -f "$2.$$" "$2" && printf "timeout\n" >"${2%.rows}.fp"; fi; rm -f "$2.$$"'
POOL
    cat > "$SCR/tk8-pool3.old" <<'POOL'
        pd_script='cc="${2%.rows}.closecand"; if timeout -k 2 300 bash "$1" "${@:7}" >"$2.$$" 2>/dev/null && rm -f "$cc" && mv -f "$2.$$" "$2"; then printf "%s\n" "$3" >"${2%.rows}.fp"; timeout -k 2 60 python3 -I -c "$4" "$2" "$5" "$6" >"$cc.$$" 2>/dev/null && mv -f "$cc.$$" "$cc"; rm -f "$cc.$$"; fi; rm -f "$2.$$"'
POOL
    cat > "$SCR/tk8-pool4.new" <<'POOL'
    elif grep -q '^# pool-timeout ' "$pd_base.rows" 2>/dev/null; then
        queue_lines=$'# queue-head\tunavailable\ttimeout'
    elif grep -q -E '^# (quota-pause|gh-stall) ' "$pd_base.rows" 2>/dev/null; then
POOL
    cat > "$SCR/tk8-pool4.old" <<'POOL'
    elif grep -q -E '^# (quota-pause|gh-stall) ' "$pd_base.rows" 2>/dev/null; then
POOL
    printf '%s\n' 'the open tickets with no version and not in Backlog, and the High or Highest tickets in a version later' > "$SCR/tk8-pool5.new"
    printf '%s\n' 'the open tickets with no version and no backlog label, and the High or Highest tickets in a version later' > "$SCR/tk8-pool5.old"
    printf '%s\n' 'under its ghq_floor (gh-quota.sh) or a read was refused (remaining ? when unknown), and' > "$SCR/tk8-pool6.new"
    printf '%s\n' 'under GHQ_SCAN_FLOOR (default 500) or a read was refused (remaining ? when unknown), and' > "$SCR/tk8-pool6.old"
    printf '%s\n' 'quota_items=""' 'tick_reads_off() { export GH_READ_OFF=1; }' > "$SCR/tk8-pool7.new"
    cat > "$SCR/tk8-pool7.old" <<'POOL'
quota_items=""
quota_floor="${GHQ_SCAN_FLOOR:-500}"
case "$quota_floor" in '' | *[!0-9]*) quota_floor=500 ;; esac
tick_reads_off() { export GH_READ_OFF=1; }
POOL
    cat > "$SCR/tk8-pool8.new" <<'POOL'
                ok) if ghq_low "$q_bucket"; then
                        quota_add "$q_tok.$q_bucket" "${GHQ_REMAINING:-?}@$(tick_epoch_hm "$GHQ_RESET")"
                    fi ;;
POOL
    cat > "$SCR/tk8-pool8.old" <<'POOL'
                ok) if [ -n "$GHQ_REMAINING" ] && [ "$GHQ_REMAINING" -lt "$quota_floor" ]; then quota_add "$q_tok.$q_bucket" "$GHQ_REMAINING@$(tick_epoch_hm "$GHQ_RESET")"; fi ;;
POOL
    cat > "$SCR/tk8-pool9.new" <<'POOL'
versionless-done= and vmismatch=, and changes no board-fp input. TICK_NO_SCAN=1 (the station
pulse's board step) starts neither next-dispatchable scan and serves the last snapshot; the
two scans otherwise run one at a time. No probe spends more than a
POOL
    cat > "$SCR/tk8-pool9.old" <<'POOL'
versionless-done= and vmismatch=, and changes no board-fp input. No probe spends more than a
POOL
    cat > "$SCR/tk8-pool10.new" <<'POOL'
    [ "${TICK_NO_SCAN:-0}" = 1 ] || tick_section_refresh "$ow_base" "$ow_gap" 'out="$(timeout -k 5 300 bash "$2" --resume-only --top 1000 --owners "$3" 2>/dev/null)" || exit 0; { printf "# tick-resume-scan ok\n"; printf "%s\n" "$out"; } >"$1.rows.$$" && mv -f "$1.rows.$$" "$1.rows"; rm -f "$1.rows.$$"' _ "$ow_base" "$HERE/next-dispatchable.sh" "$owner_keys"
POOL
    cat > "$SCR/tk8-pool10.old" <<'POOL'
    tick_section_refresh "$ow_base" "$ow_gap" 'out="$(timeout -k 5 300 bash "$2" --resume-only --top 1000 --owners "$3" 2>/dev/null)" || exit 0; { printf "# tick-resume-scan ok\n"; printf "%s\n" "$out"; } >"$1.rows.$$" && mv -f "$1.rows.$$" "$1.rows"; rm -f "$1.rows.$$"' _ "$ow_base" "$HERE/next-dispatchable.sh" "$owner_keys"
POOL
    cat > "$SCR/tk8-pool11.new" <<'POOL'
    if [ "$pd_age" -ge "$pd_gap" ] && [ "${TICK_NO_SCAN:-0}" != 1 ] && type -P flock setsid >/dev/null && mkdir -p "$pd_dir" 2>/dev/null; then
POOL
    cat > "$SCR/tk8-pool11.old" <<'POOL'
    if [ "$pd_age" -ge "$pd_gap" ] && mkdir -p "$pd_dir" 2>/dev/null; then
POOL
    cat > "$SCR/tk8-pool12.new" <<'POOL'
        pd_pid="$(tick_detach setsid -w flock -n -E 75 "$pd_base.lock" flock -w 300 -E 75 "${ow_base:-$pd_base.resume}.lock" bash -c "$pd_script" _ "$HERE/next-dispatchable.sh" "$pd_base.rows" "$pd_fp" "$close_cand_py" "$pr_repo" "$HERE/../../lib" "${pd_args[@]}")"  # prim-ok: nonblocking lock, a per-pid tmp file, only the tick reads the snapshot; gnu-ok: chief kit is Linux-only
POOL
    cat > "$SCR/tk8-pool12.old" <<'POOL'
        pd_pid="$(tick_detach setsid -w flock -n -E 75 "$pd_base.lock" bash -c "$pd_script" _ "$HERE/next-dispatchable.sh" "$pd_base.rows" "$pd_fp" "$close_cand_py" "$pr_repo" "$HERE/../../lib" "${pd_args[@]}")"  # prim-ok: nonblocking lock, a per-pid tmp file, only the tick reads the snapshot; gnu-ok: chief kit is Linux-only
POOL
    cat > "$SCR/tk8-pool13.new" <<'POOL'
    launch="$(handover_launcher "${doc%/*}" "$label")" || return 1
POOL
    cat > "$SCR/tk8-pool13.old" <<'POOL'
    launch="${doc%/*}/launch-$label.sh"
POOL
    tk8_lock_blocks "$SCR/tk8-lock"
    tk8_parked_blocks
}
tk8_lock_blocks() {
    local SCR="$1"
    mkdir -p "$SCR"
    cat > "$SCR/tk8-pool14.new" <<'LOCK'
quarter of what is left of TICK_DEADLINE_SEC; a field past it reads ?/unknown.
lock-failed=ci-guardrail:<lock call exit> names the alert queue
this tick skipped because its lock call failed; a lock another run holds stays silent.
LOCK
    cat > "$SCR/tk8-pool14.old" <<'LOCK'
quarter of what is left of TICK_DEADLINE_SEC; a field past it reads ?/unknown. The tick also
runs `scripts/worktree.sh prune` at most once an hour under a repository-shared lock;
it reuses the existing sweep's dirty/locked/in-use gates without new removal logic.
LOCK
    cat > "$SCR/tk8-pool15.new" <<'LOCK'
lock_failed=""

wto_summary=0
LOCK
    sed -n '/^if .*REPO\/scripts\/worktree\.sh" \]; then$/,/^wto_summary=0$/p' "$BASE_SUT" > "$SCR/tk8-pool15.old"
    printf '%s\n' 'skips this read, queue latency (ciq=)' > "$SCR/tk8-pool16.new"
    printf '%s\n' 'skips this read, the hourly prune below, queue latency (ciq=)' > "$SCR/tk8-pool16.old"
    cat > "$SCR/tk8-pool18.new" <<'LOCK'
ciguard_rc=1
if [ -n "$ciguard_base" ]; then
    (
        exec 9>>"$ciguard_base.lock" || exit 73
        himmel_flock -n 9 || exit $?  # prim-ok: a held lock only delays the queue a tick; gnu-ok: chief kit is Linux-only
        mv -f "$ciguard_base.alerts" "$ciguard_base.alerts.$$" || exit 1
    ) 2>/dev/null
    ciguard_rc=$?
fi
[ "$ciguard_rc" -le 1 ] || lock_failed="${lock_failed:+$lock_failed,}ci-guardrail:$ciguard_rc"
if [ "$ciguard_rc" -eq 0 ]; then
LOCK
    cat > "$SCR/tk8-pool18.old" <<'LOCK'
if [ -n "$ciguard_base" ] && flock -n "$ciguard_base.lock" mv -f "$ciguard_base.alerts" "$ciguard_base.alerts.$$" 2>/dev/null; then  # prim-ok: nonblocking, a held lock only delays the queue a tick; gnu-ok: chief kit is Linux-only; swallow-ok: nothing queued is the normal quiet tick
LOCK
    cat > "$SCR/tk8-pool19.new" <<'LOCK'
    [ -z "$lock_failed" ] || printf 'lock failed: %s\n' "$lock_failed"
    printf 'leftover worktrees: %s%s\n' "$wto_summary" "${wtc_summary:+ (ceiling alarm $wtc_summary)}"
LOCK
    cat > "$SCR/tk8-pool19.old" <<'LOCK'
    printf 'leftover worktrees: %s%s\n' "$wto_summary" "${wtc_summary:+ (ceiling alarm $wtc_summary)}"
LOCK
    cat > "$SCR/tk8-pool20.new" <<'LOCK'
    compact_field lock-failed "$lock_failed"
    compact_field focus "$focus_summary"
LOCK
    cat > "$SCR/tk8-pool20.old" <<'LOCK'
    compact_field focus "$focus_summary"
LOCK
    cat > "$SCR/tk8-pool21.new" <<'LOCK'
    [ -z "$lock_failed" ] || printf 'ACTION lock-failed=%s: the lock call itself failed, so the job did not run; check the flock tool and the lock files in %q\n' "$lock_failed" "${TICK_STATE_DIR:-$HOME/.himmel/state}"
    if [ "$owed_stale_n" -gt 0 ]; then
LOCK
    cat > "$SCR/tk8-pool21.old" <<'LOCK'
    if [ "$owed_stale_n" -gt 0 ]; then
LOCK
    cat > "$SCR/tk8-pool22.new" <<'LOCK'
    local -a session=(setsid -w)
    shift 2
LOCK
    cat > "$SCR/tk8-pool22.old" <<'LOCK'
    shift 2
LOCK
    cat > "$SCR/tk8-pool23.new" <<'LOCK'
    # shellcheck source=../../lib/portable-time.sh
    . "$HERE/../../lib/portable-time.sh"
    tried="$(portable_mtime "$base.tried")"
LOCK
    cat > "$SCR/tk8-pool23.old" <<'LOCK'
    tried="$(stat -c %Y "$base.tried" 2>/dev/null)" || tried=0  # gnu-ok: chief kit is Linux-only; swallow-ok: never tried reads old
LOCK
    cat > "$SCR/tk8-pool24.new" <<'LOCK'
    if ! command -v setsid >/dev/null 2>&1; then
        session=(python3 -I -c 'import os, sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])')
    fi
    pid="$(tick_detach "${session[@]}" "${HIMMEL_FLOCK_BIN:-flock}" -n -E 75 "$base.lock" bash -c "$@")"  # prim-ok: nonblocking lock, a per-pid tmp file, only the tick reads the cache
LOCK
    cat > "$SCR/tk8-pool24.old" <<'LOCK'
    pid="$(tick_detach setsid -w flock -n -E 75 "$base.lock" bash -c "$@")"  # prim-ok: nonblocking lock, a per-pid tmp file, only the tick reads the cache; gnu-ok: chief kit is Linux-only
LOCK
}
tk8_parked_blocks() {
    cat > "$SCR/tk8-pool14.new" <<'POOL'
`# pool-dispatchable <KEY>` lines keep the parked keys (the waiter wakes on them); dispatchable=<n>, on the tick beside
pool-parked= and in chief-wait.sh, counts the listed rows minus the parked ones.
POOL
    cat > "$SCR/tk8-pool14.old" <<'POOL'
`# pool-dispatchable <KEY>` lines and chief-wait.sh's dispatchable= are unchanged.
POOL
    printf '%s\n' 'pool_owed_n=""' 'pool_startable=""' > "$SCR/tk8-pool15.new"
    printf '%s\n' 'pool_owed_n=""' > "$SCR/tk8-pool15.old"
    cat > "$SCR/tk8-pool16.new" <<'POOL'
                [ "$pool_parked_n" -gt 0 ] || { pool_parked_n=""; pool_owed_n=""; }
                [ -z "$pool_parked_n" ] || pool_startable="$pool_free"
POOL
    cat > "$SCR/tk8-pool16.old" <<'POOL'
                [ "$pool_parked_n" -gt 0 ] || { pool_parked_n=""; pool_owed_n=""; }
POOL
    printf '%s\n' '    compact_field pool-parked "$pool_parked_n"' '    compact_field dispatchable "$pool_startable"' > "$SCR/tk8-pool17.new"
    printf '%s\n' '    compact_field pool-parked "$pool_parked_n"' > "$SCR/tk8-pool17.old"
    cat > "$SCR/tk8-pool18.new" <<'POOL'
        elif [ "$(pi_age "$pi_out/.lock")" -lt 3660 ] || [ "$(pi_age "$pi_out/.launch")" -lt 3660 ]; then
            plan_index_summary=REFRESHING
POOL
    cat > "$SCR/tk8-pool18.old" <<'POOL'
        elif [ -d "$pi_out/.lock" ] || [ -d "$pi_out/.launch" ]; then
            pi_lk="$pi_out/.lock"; [ -d "$pi_lk" ] || pi_lk="$pi_out/.launch"
            if [ "$(pi_age "$pi_lk")" -ge 3600 ]; then plan_index_summary=FAIL:lock-stuck; else plan_index_summary=REFRESHING; fi
POOL
    cat > "$SCR/tk8-pool19.new" <<'POOL'
        if grep -q '^pool-stale=' < <(printf '%s\n' "$out") && ! grep -q '^pool-stale=skip$' < <(printf '%s\n' "$out"); then
POOL
    cat > "$SCR/tk8-pool19.old" <<'POOL'
        if printf '%s\n' "$out" | grep -q '^pool-stale=' && ! printf '%s\n' "$out" | grep -q '^pool-stale=skip$'; then
POOL
    cat > "$SCR/tk8-pool20.new" <<'POOL'
    if grep -q '^vmismatch=[0-9][0-9]*$' < <(printf '%s\n' "$vm_out") && ! grep -q "$(printf '\tUNKNOWN$')" < <(printf '%s\n' "$vm_out"); then
POOL
    cat > "$SCR/tk8-pool20.old" <<'POOL'
    if printf '%s\n' "$vm_out" | grep -q '^vmismatch=[0-9][0-9]*$' && ! printf '%s\n' "$vm_out" | grep -q "$(printf '\tUNKNOWN$')"; then
POOL
    cat > "$SCR/tk8-pool21.new" <<'POOL'
    elif grep -q 'is not frozen' < <(printf '%s\n' "$lk_out"); then
POOL
    cat > "$SCR/tk8-pool21.old" <<'POOL'
    elif printf '%s\n' "$lk_out" | grep -q 'is not frozen'; then
POOL
    cat > "$SCR/tk8-pool22.new" <<'POOL'
        grep -q '^ALERT' < <(printf '%s\n' "$rm_out") && rm_alert=",ALERT"
        grep -q '^PARTIAL' < <(printf '%s\n' "$rm_out") && rm_alert="$rm_alert,partial"
POOL
    cat > "$SCR/tk8-pool22.old" <<'POOL'
        printf '%s\n' "$rm_out" | grep -q '^ALERT' && rm_alert=",ALERT"
        printf '%s\n' "$rm_out" | grep -q '^PARTIAL' && rm_alert="$rm_alert,partial"
POOL
}
tk8_unpart() {
    cat > "$SCR/tk8-part" <<'PART'
tick_progress=0
[ "${TICK_PROGRESS:-0}" != 1 ] || tick_progress=1
unset TICK_PROGRESS
tick_t0="${EPOCHREALTIME:-}"
tick_t0="${tick_t0//[!0-9]/}"
tick_t0="${tick_t0:-${SECONDS}000000}"
tick_last=0
tick_part() {
    [ "$tick_progress" = 1 ] || return 0
    local now="${EPOCHREALTIME:-}"
    now="${now//[!0-9]/}"
    now=$(((${now:-${SECONDS}000000} - tick_t0) / 1000))
    [ "$now" -ge "$tick_last" ] || now=$tick_last
    tick_last=$now
    printf '# tick-part %s %s\n' "$now" "$*"
}
tick_bound() {
==
tick_bound() {
%%
tick_part workers
legs_summary=""
==
legs_summary=""
%%
tick_part prs "workers=$legs_summary tails=$tails_summary"
tick_deadline_off
pr_refused="$(mktemp "${TICK_TMPDIR:-
==
tick_deadline_off
pr_refused="$(mktemp "${TICK_TMPDIR:-
%%
tick_part pool "prs=$prs"
pool_free=""
==
pool_free=""
%%
tick_part checks "pool=$pool_summary"
[ "$tick_progress" != 1 ] || printf '%s\n' "$queue_lines"
board_fp=""
==
board_fp=""
%%
tick_part usage
bank_cache="${TICK_BANK_CACHE_FILE:-
==
bank_cache="${TICK_BANK_CACHE_FILE:-
%%
tick_part fleet "$([ "${CADENCE_USAGE_LANE:-${WORKER_SESSION_LANE:-native}}" = openrouter ] || printf 'usage=%s' "$bank")"
fleet_cttl="${TICK_FLEET_CENSUS_TTL:-$((tick_wait_gap + 60))}"; case "$fleet_cttl" in '' | *[!0-9]*) fleet_cttl=$((tick_wait_gap + 60)) ;; esac
==
fleet_cttl="${TICK_FLEET_CENSUS_TTL:-$((tick_wait_gap + 60))}"; case "$fleet_cttl" in '' | *[!0-9]*) fleet_cttl=$((tick_wait_gap + 60)) ;; esac
%%
tick_part rest "usage=$bank fleet=$fleet"
api_credit_lines=''
==
api_credit_lines=''
%%
tick_part output
if [ "$verbose" -eq 1 ]; then
==
if [ "$verbose" -eq 1 ]; then
%%
    [ "$tick_progress" = 1 ] || printf '%s\n' "$queue_lines"
fi
==
    printf '%s\n' "$queue_lines"
fi
%%
tick_part observe
if [ -n "${pr_list_rc:-}" ] && [ $((tick_deadline - SECONDS)) -ge 5 ]; then
==
if [ -n "${pr_list_rc:-}" ] && [ $((tick_deadline - SECONDS)) -ge 5 ]; then
%%
tick_part end
(exit "$tick_rc")
==
(exit "$tick_rc")
%%
PART
    python3 -I -c '
import sys
text = open(sys.argv[1], encoding="utf-8").read()
for block in open(sys.argv[2], encoding="utf-8").read().split("%%\n")[:-1]:
    new, old = (part.rstrip("\n") for part in block.split("==\n"))
    text = text.replace("\n" + new, "\n" + old, 1)
sys.stdout.write(text)
' "$1" "$SCR/tk8-part"
}
tk8_unpool() {
    python3 -I -c '
import sys
text = open(sys.argv[1], encoding="utf-8").read()
for n in map(str, range(19, 23)):
    new, old = (open(sys.argv[2] + n + ext, encoding="utf-8").read().rstrip("\n") for ext in (".new", ".old"))
    text = text.replace(new, old, 1)
for n in map(str, range(1, 14)):
    new, old = (open(sys.argv[2] + n + ext, encoding="utf-8").read().rstrip("\n") for ext in (".new", ".old"))
    text = text.replace(new, old, 1)
for n in map(str, (*range(14, 17), *range(18, 25))):
    new, old = (open(sys.argv[4] + n + ext, encoding="utf-8").read().rstrip("\n") for ext in (".new", ".old"))
    text = text.replace(new, old, 1)
for n in map(str, range(13, 23)):
    new, old = (open(sys.argv[3] + n + ext, encoding="utf-8").read().rstrip("\n") for ext in (".new", ".old"))
    text = text.replace(new, old, 1)
for n in map(str, range(14, 19)):
    new, old = (open(sys.argv[2] + n + ext, encoding="utf-8").read().rstrip("\n") for ext in (".new", ".old"))
    text = text.replace(new, old, 1)
new = open(sys.argv[5], encoding="utf-8").read()
old = new.replace("export LC_ALL=C; awk", "LC_ALL=C awk", 1)
text = text.replace("\n" + new, "\n" + old, 1)
sys.stdout.write(text)
' <(tk8_unpart "$1") "$SCR/tk8-pool" "$SCR/tk8-bg" "$SCR/tk8-lock/tk8-pool" "$SCR/tk8-livestate"
}
TK8_ARMREF_PIN=d3e33490e69c75bda6ffbbee45cb4e5ca1394630e89b5a48617f38d2b5148b6c
tk8_armref_sum() {
    sed -n '/^armed-refused=<job>@<fired>/,/^$/p' "$1" > "$2-help"
    sed -n '/^armref_tail=""$/,/^stall_tail=""$/{/^stall_tail=""$/!p;}' "$1" > "$2-scan"
    sed -n '/^    \[ -z "\$armref_lines" \]/p' "$1" > "$2-verbose"
    sed -n '/^    \[ -z "\$alertfail_tail" \] || printf/{N;p;}' "$1" > "$2-after-alert"
    sed -n '/\$alertfail_tail\$armref_tail\$slotage_tail/p' "$1" > "$2-compact"
    cat "$2"-{help,scan,verbose,after-alert,compact} | sha256sum | cut -d' ' -f1
}
tk8_armref_caught() {
    if cmp -s "$SUT" "$1" || [ "$(tk8_armref_sum "$1" "$SCR/tk8-armref-m")" = "$TK8_ARMREF_PIN" ]; then echo 0; else echo 1; fi
}
tk8_diff() {
    diff -U0 "$1" <(sed -e 's/,labels,mergeable --jq\(.*\)((\[\.statusCheckRollup\(.*\) + (if \.mergeable == "CONFLICTING" then 1 else 0 end)), (\.headRefOid/,labels --jq\1([.statusCheckRollup\2, (.headRefOid/' -e 's/\$alertfail_tail\$armref_tail\$slotage_tail/$alertfail_tail$slotage_tail/' -e 's/ or reason\.startswith(("held by fill-order ", "held by line "))$/ or reason.startswith("held by fill-order ")/' -e 's/^\( *[a-z_]*="\$(\)worker_status_lines "\$leg_doc" 2>\/dev\/null | \(.*\) | tail -n 1)"/\1\2 "$leg_doc" 2>\/dev\/null | tail -n 1)"/' <(tk8_unpool "$2")) | awk -v dir="$SCR" -v b1="$SCR/tk8-blk1" -v b2="$SCR/tk8-blk2" -v b3="$SCR/tk8-blk3" -v b4="$SCR/tk8-blk4" -v r1=0 -v r2=0 -v r3=0 -v r4=0 '
        function load(f, k,   l, s) { s = ""; while ((getline l < f) > 0) { s = s "\n+" l; if (l ~ /untracked/) seen["+" l] = 1 } close(f); blk[k] = s "\n" }
        function flush(   body, k, i, n, a, rem, bad, hit, left) {
            if (h == "") return
            body = h; sub(/^[^\n]*\n/, "", body)
            bad = (h ~ /\n-/); rem = "\n" body "\n"; hit = 0
            for (k = 5; k <= 18; k++) if (rem == blk[k]) { h = ""; return }
            for (k = 1; k <= 4; k++) if ((i = index(rem, blk[k])) > 0) { rem = substr(rem, 1, i - 1) substr(rem, i + length(blk[k]) - 1); hit = k }
            n = split(rem, a, "\n"); left = 0
            for (i = 2; i < n; i++) { left++; if (a[i] in seen) bad = 1 }
            if (hit == 1 && left != r1) bad = 1
            if (hit == 2 && left != r2) bad = 1
            if (hit == 3 && left != r3) bad = 1
            if (hit == 4 && left != r4) bad = 1
            if (left > 0 && h !~ /faults|tick_slack|FLEET_LAUNCH_/ && body != "+    [ -z \"$untracked_lines\" ] || printf \047%s\\n\047 \"$untracked_lines\"" && body != "+    compact_field untracked \"$untracked_summary\"" && body != "+    compact_field close-tracks \"$close_summary\"\n+    compact_field overdue-proofs \"$overdue_summary\"") bad = 1
            if (bad) print h
            h = ""
        }
        BEGIN {
            load(b1, 1); load(b2, 2); load(b3, 3); load(b4, 4)
            load(dir "/tk8-dev-scan", 5); load(dir "/tk8-dev-verbose", 6); load(dir "/tk8-dev-compact", 7)
            load(dir "/tk8-armref-help", 8); load(dir "/tk8-armref-scan", 9); load(dir "/tk8-armref-verbose", 10)
            load(dir "/tk8-hr-help", 11); load(dir "/tk8-hr-scan", 12); load(dir "/tk8-hr-verbose", 13); load(dir "/tk8-hr-parked", 14)
            load(dir "/tk8-ac-help", 15); load(dir "/tk8-ac-scan", 16); load(dir "/tk8-ac-verbose", 17); load(dir "/tk8-ac-compact", 18)
        }
        /^@@/ { flush(); h = $0; next }
        h != "" { h = h ORS $0 }
        END { flush() }'
}

if want_row TK8; then
    echo "# TK8 only the witness line and state hook remain after accounting for reviewed tick additions"
    if [ "$HAVE_BASE" = 1 ]; then
        tk8_blocks
        d="$(tk8_diff "$BASE_SUT" "$SUT")"
        same 'TK8 exactly two hunks' "$(grep -c '^@@' <<<"$d")" 2
        base_last="$(wc -l < "$BASE_SUT")"
        first="$(grep '^@@' <<<"$d" | sed -n 1p)"; second="$(grep '^@@' <<<"$d" | sed -n 2p)"
        same 'TK8 hunk 1 inserts one line after base line 25 (24 plus the shellcheck directive line)' "${first%% +*}" '@@ -25,0'
        same "TK8 hunk 2 starts after the base file's last line" "${second%% +*}" "@@ -$base_last,0"
        same 'TK8 the witness line is spec D5 byte for byte' "$(grep -c -F -x '+{ read -r himmel_state_mono0 _ </proc/uptime; } 2>/dev/null || himmel_state_mono0=' <<<"$d")" 1
        same 'TK8 no part marker is left over' "$(grep -c '^+tick_part ' <<<"$d")" 0
        same 'TK8 no base line is removed' "$(grep -c '^-[^-]' <<<"$d")" 0
        same 'TK8-insert every line of an inserted slack hunk names a slack variable or a locator' "$(diff -U0 "$BASE_SUT" "$SUT" | awk '/^@@/ { flush(); next } /^\+\+\+/ { next } /^\+/ { if ($0 ~ /tick_slack|FLEET_LAUNCH_/) slack = 1; else other = 1 } function flush() { if (slack && other) n++; slack = 0; other = 0 } END { flush(); print n + 0 }')" 0
        sed 's/capacity="UNDERFILLED:\$((10#\$fleet_cap - 10#\$fleet_live))"/capacity="UNDERFILLED:$((10#$fleet_cap - 10#$fleet_live + 0))"/' "$SUT" > "$SCR/tk8-mut-removed.sh"
        same 'TK8-mut-removed an edit to base line capacity= is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-removed.sh" | grep -c '^@@')" 3
        sed 's/^            launch = row\["given"\]$/            launch = row["other"]/' "$SUT" > "$SCR/tk8-mut-dev.sh"
        same 'TK8 an edit inside the deviation scan is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-dev.sh" | grep -c '^@@')" 3
        sed 's/^    untracked_rc=0$/    untracked_rc=1/' "$SUT" > "$SCR/tk8-mut-in.sh"
        same 'TK8 an edit inside the untracked scan block is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-in.sh" | grep -c '^@@')" 3
        sed '/^untracked_summary=""$/i\
    : adjacent unsigned edit' "$SUT" > "$SCR/tk8-mut-adj.sh"
        same 'TK8 an added line next to the untracked scan block is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-adj.sh" | grep -c '^@@')" 3
        sed '/^per new line, clears its saved set/i\
adjacent unsigned doc edit' "$SUT" > "$SCR/tk8-mut-doc.sh"
        same 'TK8 an added line next to the untracked doc header is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-doc.sh" | grep -c '^@@')" 3
        sed 's/^    close_rc=0$/    close_rc=1/' "$SUT" > "$SCR/tk8-mut-ct.sh"
        same 'TK8 an edit inside the close-tracks block is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-ct.sh" | grep -c '^@@')" 3
        sed 's/^    compact_field overdue-proofs "\$overdue_summary"$/    compact_field overdue-proofs "$close_summary"/' "$SUT" > "$SCR/tk8-mut-cf.sh"
        same 'TK8 an edit to the close-tracks field lines is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-cf.sh" | grep -c '^@@')" 3
        sed 's/^ledger failing), never zero;/ledger failing), never nil;/' "$SUT" > "$SCR/tk8-mut-hd.sh"
        same 'TK8 an edit inside the close-tracks header paragraph is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-hd.sh" | grep -c '^@@')" 3
        sed 's/pr list --limit 200 --json number/pr list --limit 100 --json number/' "$SUT" > "$SCR/tk8-mut-pr.sh"
        same 'TK8 another edit on the open-PR read line is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-pr.sh" | grep -c '^@@')" 3
        sed 's/^armref_lines=""$/armref_lines="x"/' "$SUT" > "$SCR/tk8-mut-ar.sh"
        same 'TK8 an edit inside the armed-refused block is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-ar.sh" | grep -c '^@@')" 3
        sed 's/^    api_credit_lines="\$(timeout -k 1 /    api_credit_lines="$(timeout -k 2 /' "$SUT" > "$SCR/tk8-mut-ac.sh"
        same 'TK8 an edit inside the api-credit block is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-ac.sh" | grep -c '^@@')" 3
        sed 's/\$alertfail_tail\$armref_tail\$slotage_tail/$alertfail_tail$slotage_tail/' "$SUT" > "$SCR/tk8-mut-tok.sh"
        ok 'TK8 a compact line without the armed-refused field moves the armed-refused digest' "$(tk8_armref_caught "$SCR/tk8-mut-tok.sh")"
        awk 'index($0, "[ -z \"$armref_lines\" ] ||") == 5 { moved = $0; next } { print } index($0, "$alertfail_tail$armref_tail$slotage_tail") { print moved }' "$SUT" > "$SCR/tk8-mut-mv.sh"
        ok 'TK8 a moved armed-refused verbose line moves the armed-refused digest' "$(tk8_armref_caught "$SCR/tk8-mut-mv.sh")"
        sed 's/elif \[ "\$rc" -eq 124 \]/elif [ "$rc" -eq 125 ]/' "$SUT" > "$SCR/tk8-mut-pool.sh"
        same 'TK8 an edit inside the capped-pool-pass line is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-pool.sh" | grep -c '^@@')" 3
        sed 's/"\$shown" -lt 3/"$shown" -lt 4/' "$SUT" > "$SCR/tk8-mut-bgwarn.sh"
        same 'TK8 an edit inside the background-failure report is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-bgwarn.sh" | grep -c '^@@')" 3
        sed 's/with no version and not in Backlog, and the High/with no version and in Backlog, and the High/' "$SUT" > "$SCR/tk8-mut-unplaced.sh"
        same 'TK8 another edit on the unplaced help line is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-unplaced.sh" | grep -c '^@@')" 3
        sed 's/ok) if ghq_low "\$q_bucket"; then/ok) if ghq_low core; then/' "$SUT" > "$SCR/tk8-mut-floor.sh"
        same 'TK8 an edit to the shared quota-floor line is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-floor.sh" | grep -c '^@@')" 3
        sed 's/,labels,mergeable --jq/,labels --jq/' "$SUT" > "$SCR/tk8-mut-half.sh"
        same 'TK8 a conflict count with no mergeable field is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-half.sh" | grep -c '^@@')" 3
        sed 's/^tick_part usage$/tick_part spend/' "$SUT" > "$SCR/tk8-mut-part.sh"
        same 'TK8 another edit on a part marker is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-part.sh" | grep -c '^@@')" 3
        awk '/^tick_part usage$/ { next } { print } /^tick_part checks / { print "tick_part usage" }' "$SUT" > "$SCR/tk8-mut-part-moved.sh"
        same 'TK8 a part marker moved to another place is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-part-moved.sh" | grep -c '^@@')" 3
        awk '/^tick_part observe$/ { next } /^tick_rc=\$\?$/ { print "tick_part observe" } { print }' "$SUT" > "$SCR/tk8-mut-part-end.sh"
        same 'TK8 a part marker moved inside the end of the file is left over' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-part-end.sh" | grep -c '^+tick_part ')" 1
        sed 's/reason\.startswith("stackable on ")/reason.startswith("stacked on ")/' "$SUT" > "$SCR/tk8-mut-holder.sh"
        same 'TK8 another edit on the holder line is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-holder.sh" | grep -c '^@@')" 3
        sed '/^ *ready_line=/s/READY/LIVE/' "$SUT" > "$SCR/tk8-mut-scan.sh"
        same 'TK8 another edit on a scoped worker scan is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-scan.sh" | grep -c '^@@')" 3
        sed "s/grep -q 'is not frozen' </grep -q 'not frozen' </" "$SUT" > "$SCR/tk8-mut-pipe.sh"
        same 'TK8 another edit on a line that no longer reads through a pipe is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-pipe.sh" | grep -c '^@@')" 3
        sed '/^    livestate_bytes=/s/length(\$0) + 1/length($0) + 2/' "$SUT" > "$SCR/tk8-mut-livestate.sh"
        same 'TK8 another edit on the live-state byte count is a third hunk' "$(tk8_diff "$BASE_SUT" "$SCR/tk8-mut-livestate.sh" | grep -c '^@@')" 3
    else
        skip "TK8 base commit $BASE_SHA is absent from this clone"
    fi
fi

if want_row TK3; then
    echo "# TK3 with no DB the tick's stdout is byte-equal to the pinned base"
    if [ "$HAVE_BASE" = 1 ]; then
        norm() { sed -E 's/(unowned-prs=[^ ]*:)[0-9]+m/\1Nm/g; s/(dependabot=)[0-9]+:[0-9]+m:[0-9]+m/\1N:Nm:Nm/g; s/ (close-tracks|overdue-proofs)=([0-9]+|\?)//g; s/ ciwait=[^ ]*//g; s/ held=[^ ]*//g' "$1" | sed -e "s#$BASE#TREE#g" -e "s#$WT#TREE#g"; }
        rm -rf "$DB"
        CI_CADENCE_STATE="$W/tk3-base.cadence" run_tick "$W/tk3-base" "$BASE_SUT"
        CI_CADENCE_STATE="$W/tk3-head.cadence" run_tick "$W/tk3-head"
        same 'TK3 stdout is byte-equal (normalized minutes-since fields)' "$(norm "$W/tk3-head.out" | cksum)" "$(norm "$W/tk3-base.out" | cksum)"
        same 'TK3 exit status equals the base run' "$(cat "$W/tk3-head.rc")" "$(cat "$W/tk3-base.rc")"
    else
        skip "TK3 base commit $BASE_SHA is absent from this clone"
    fi
fi

if want_row TK4; then
    echo "# TK4 past the deadline the hook does not run, and an unsampled pair reads stale"
    fresh_db
    set_observe marker
    before="$(ls "$DB/spool" | tr '\n' ' ')"
    export STUB_PR_SLEEP=2
    export TICK_DEADLINE_SEC=1
    run_tick "$W/tk4"
    unset STUB_PR_SLEEP TICK_DEADLINE_SEC
    ok 'TK4 SECONDS past the deadline: the hook did not run' "$([ ! -f "$W/tk4.mark" ] && echo 1 || echo 0)"
    same 'TK4 the spool is unchanged' "$(ls "$DB/spool" | tr '\n' ' ')" "$before"
    drained
    run_tick "$W/tk4b"
    wait_for 40 qhas "SELECT 1 FROM ingest_obs WHERE phase='assessed' AND scope LIKE 'queue:%'"
    drained
    boot="$(cat /proc/sys/kernel/random/boot_id)"
    later_now="$(date -u -d '+16 min' +%Y-%m-%dT%H:%M:%S.000Z)"
    later_mono="$boot:$(( $(upcs) + 16 * 60 * 100 ))"
    ss="$(HIMMEL_STATE_NOW="$later_now" HIMMEL_STATE_MONO="$later_mono" st shadow-status --json)"
    same 'TK4 the queue pair is stale 16 minutes later' "$(printf '%s' "$ss" | "$REAL_NODE" -e 'const s=JSON.parse(require("fs").readFileSync(0));console.log(s.pairs.filter(p=>p.scope.startsWith("queue:")).map(p=>p.fresh).join(","))')" false
    same 'TK4 clean_days is 0' "$(printf '%s' "$ss" | "$REAL_NODE" -e 'console.log(JSON.parse(require("fs").readFileSync(0)).clean_days)')" 0
    set_observe real
fi

if want_row TK5; then
    echo "# TK5 nothing wakes on the DB, and only the allowed files name himmel-state"
    same 'TK5 wake-rules.tsv names no state-db' "$(grep -c 'state-db' "$SUITE_HERE/wake-rules.tsv")" 0
    rules_out="$(bash "$SUITE_HERE/chief-wait.sh" --rules 2>/dev/null)"; rules_rc=$?
    ok 'TK5 chief-wait.sh --rules runs and prints rules' "$([ "$rules_rc" -eq 0 ] && [ -n "$rules_out" ] && echo 1 || echo 0)"
    same 'TK5 chief-wait.sh --rules lists none' "$(printf '%s\n' "$rules_out" | grep -c 'state-db')" 0
    if git -C "$SRC" rev-parse --git-dir >/dev/null 2>&1; then
        grep_out="$(git -C "$SRC" grep -l 'himmel-state' -- scripts marketplace)"; grep_rc=$?
        ok 'TK5 git grep himmel-state finds the state files' "$([ "$grep_rc" -eq 0 ] && [ -n "$grep_out" ] && echo 1 || echo 0)"
        names="$(printf '%s\n' "$grep_out" | grep -v -e '^scripts/state/' -e '^scripts/lint/' -e '^scripts/handover/chief-kit/tick.sh$' -e '^scripts/handover/chief-kit/test-tick-state-db.sh$' -e '^scripts/handover/chief-kit/test-tick-state-db-[bc]\.sh$' -e '^scripts/upstreams/test-upstream-watch.sh$' -e '^scripts/evidence/drivers/' -e '^scripts/handover/chief-kit/gen-judge-brief\.py$' -e '^scripts/handover/chief-kit/test-line-pass\.sh$' -e '^scripts/handover/chief-kit/test-write-verdict\.sh$' -e '^scripts/lib/go-step-record\.sh$' -e '^scripts/lib/test-go-step-record\.sh$' -e '^scripts/cr/pr-check-context\.sh$' -e '^scripts/lib/review-paths\.tsv$' -e '^scripts/verify/README\.md$' -e '^scripts/verify/live-target\.mjs$' -e '^scripts/verify/test-live-target\.sh$' -e '^scripts/config-ui/soaks\.ts$' -e '^scripts/config-ui/status-way\.ts$' -e '^scripts/config-ui/server\.ts$' -e '^scripts/config-ui/public/soaks\.js$' -e '^scripts/config-ui/tests/soaks\.test\.ts$' -e '^scripts/himmel-doctor\.sh$' -e '^scripts/station-ops/units/himmel-state-ledger\.timer$' -e '^scripts/himmelctl/lib/cadence-registry\.json$' -e '^scripts/test-himmel-doctor\.sh$' -e '^scripts/qa/build-sanitized-snapshot\.mjs$' -e '^scripts/qa/qa-world\.mjs$' -e '^scripts/qa/snapshot\.test\.mjs$' -e '^scripts/handover/test-merge-on-green\.sh$' -e '^scripts/handover/test-merge-on-green-c\.sh$' -e '^scripts/handover/chief-kit/status-drift\.sh$' -e '^scripts/handover/chief-kit/test-status-drift\.sh$' -e '^scripts/luna/cadence-alert\.sh$' -e '^scripts/config-ui/tests/status-alerts\.test\.ts$' -e '^scripts/test-doctor-cadence\.sh$' -e '^scripts/handover/chief-kit/test-branch-owners\.sh$' | tr '\n' ' ')"
        same 'TK5 git grep himmel-state lists only state, lint, tick.sh and this suite (the unrelated upstream-watch test, the suite of the paper writer, the evidence drivers, the GO step recorder with its suite, the CR guarded-path list and its path table, the live-target router with its suite and README, the read-only soaks feed, its page, route and test, the Status page reader of who noted a step (status-way.ts), himmel-doctor.sh, its suite, the state-ledger timer, the list of jobs that names this timer, the blackbox sandbox builder with its suite, the merge suite that builds an imported list, the drift report with its suite, and the failure sink that keeps alerts as rows, with the tests of their place on the page and of the daily doctor run, and the suite of the branch owners, aside)' "$names" ''
    else
        skip 'TK5 the git grep half needs a git checkout'
    fi
fi

pr_row 12 a > "$W/rows.tsv"
GATE_PID=""
DGATE_PID=""
GATE_DRAIN=""
gate_on() {
    rm -f "$W/gate.held" "$W/dgate.held"
    flock "$DB/ingest.lock" bash -c ': > "$1"; exec sleep 600' _ "$W/gate.held" &
    GATE_PID=$!
    wait_for 60 test -e "$W/gate.held"
    [ -z "$GATE_DRAIN" ] && return 0
    ( cd "$DB" && exec flock drain.lock bash -c ': > "$1"; exec sleep 600' _ "$W/dgate.held" ) &
    DGATE_PID=$!
    wait_for 60 test -e "$W/dgate.held"
}
kill_tree() { pkill -P "$1" 2>/dev/null; kill "$1" 2>/dev/null; wait "$1" 2>/dev/null; }
gate_off() {
    [ -z "$DGATE_PID" ] || { kill_tree "$DGATE_PID"; DGATE_PID=""; }
    [ -z "$GATE_PID" ] || { kill_tree "$GATE_PID"; GATE_PID=""; }
}
obs_run() {
    local m0 doc="$DOC"
    read -r m0 _ </proc/uptime
    bash "$OBSERVE_REAL" --repo-dir "$W/repo" --read-ok 1 --limit 200 --tick-elapsed 0 --mono0 "$m0" --doc "$doc" --grace 10 \
        --tick-unowned none --owner-keys " " "$@" < "${OBS_ROWS:-$W/rows.tsv}"
}
skips_are() { [ "$(skip_total)" = "$1" ]; }
no_obs_left() { [ "$(spool_n '\.obs$')" = 0 ]; }
skip_total() { echo $(( $(spool_n '^skip\.[0-9]+$') + $(q 'SELECT coalesce(sum(skips),0) FROM ingest_runs') )); }
spool_n() { local n; n="$(ls "$DB/spool" 2>/dev/null | grep -c -E "$1")"; echo "${n:-0}"; }
gen_now() { cut -d' ' -f1 "$DB/active"; }
mkrel() { mkdir -p -m 700 "$DB/test-release"; }
release() { mkrel; : > "$DB/test-release/$1"; }
big_rows() {
    awk -v want="$(( $1 * 1024 ))" -v h="$HEX40" 'BEGIN { while (bytes < want) { i++; l = sprintf("%d\tfeat/b%d\tfalse\tme\tfalse\t2026-12-01T09:00:00Z\t0\t%s\t2026-11-30T09:00:00Z\t\n", i + 1000, i, h); printf "%s", l; bytes += length(l) } }' > "$2"
}
mk_drop() {
    printf '{"generation":%s,"at":"%s","boot":"%s","mono":%s,"reason":"test","scopes":["prs:o/n"]}' "$(gen_now)" "$(ago 0)" "$(cat /proc/sys/kernel/random/boot_id)" "$(upcs)" > "$DB/spool/$1.drop"
}
fill_obs() {
    local i
    for i in $(seq "$1"); do obs_run >/dev/null 2>&1; done
}
reset_spool() { rm -rf "$DB/spool/"* "$DB/spool/".[!.]* 2>/dev/null; }
mkdir -p "$W/repo"
pass_through() { :; }

if want_row TK7; then
    echo "# TK7 admission bounds through the real observe.sh"
    fresh_db
    gate_on
    g="$(gen_now)"
    fill_obs 49
    same 'TK7 49 entries admitted' "$(spool_n '\.obs$')" 49
    obs_run >/dev/null 2>&1 &
    ra=$!
    obs_run >/dev/null 2>&1 &
    rb=$!
    wait "$ra" "$rb" 2>/dev/null
    same 'TK7 two producers racing at 49 entries leave exactly 50 .obs' "$(spool_n '\.obs$')" 50
    same 'TK7 and exactly one .drop' "$(spool_n '\.drop$')" 1
    ok 'TK7 the drop reason is full' "$(grep -l '"reason":"full"' "$DB/spool/"*.drop >/dev/null 2>&1 && echo 1 || echo 0)"
    same 'TK7 every entry and drop name starts with its generation' "$(ls "$DB/spool" | grep -v -e "^$g-" -e '^skip\.[0-9]*$' -e '^overflow' | tr '\n' ' ')" ''
    reset_spool
    fill_obs 48
    first="$(ls "$DB/spool" | sed -n 1p)"
    cp -a "$DB/spool/$first" "$DB/spool/$g-$g-1-1-aaaaaaa1.tmp"; cp -a "$DB/spool/$first" "$DB/spool/$g-$g-1-2-aaaaaaa2.tmp"
    obs_run >/dev/null 2>&1
    same 'TK7 48 .obs and two .tmp/: the next entry is a drop, not admitted' "$(spool_n '\.obs$')" 48
    ok 'TK7 that drop is a full drop' "$(grep -l '"reason":"full"' "$DB/spool/"*.drop >/dev/null 2>&1 && echo 1 || echo 0)"
    reset_spool
    fill_obs 1
    first="$(ls "$DB/spool" | sed -n 1p)"
    head -c $((15 * 1024 * 1024 + 900 * 1024)) /dev/zero > "$DB/spool/$first/pad"
    big_rows 400 "$W/rows400.tsv"
    OBS_ROWS="$W/rows400.tsv" obs_run >/dev/null 2>&1
    ok 'TK7 15.9 MiB present: a 400 KiB entry becomes a full drop (prospective bytes)' "$(grep -l '"reason":"full"' "$DB/spool/"*.drop >/dev/null 2>&1 && [ "$(spool_n '\.obs$')" = 1 ] && echo 1 || echo 0)"
    reset_spool
    big_rows 600 "$W/rows600.tsv"
    OBS_ROWS="$W/rows600.tsv" obs_run >/dev/null 2>&1
    ok 'TK7 a 600 KiB entry becomes a size drop' "$(grep -l '"reason":"size"' "$DB/spool/"*.drop >/dev/null 2>&1 && [ "$(spool_n '\.obs$')" = 0 ] && echo 1 || echo 0)"
    reset_spool
    for i in $(seq 500); do mk_drop "$g-$g-5-$i-bbbbbbbb"; done
    OBS_ROWS="$W/rows600.tsv" obs_run >/dev/null 2>&1
    same 'TK7 at 500 .drop markers the next creates overflow' "$(spool_n '^overflow$')" 1
    same 'TK7 and no 501st drop' "$(spool_n '\.drop$')" 500
    reset_spool
    flock "$DB/spool.lock" sleep 3 &
    lockpid=$!
    sleep 0.2
    obs_run >/dev/null 2>&1 &
    p1=$!
    obs_run >/dev/null 2>&1 &
    p2=$!
    obs_run >/dev/null 2>&1 &
    p3=$!
    wait "$p1" "$p2" "$p3" "$lockpid" 2>/dev/null
    same 'TK7 spool.lock held 3 s, three producers: exactly one overflow' "$(spool_n '^overflow$')" 1
    same 'TK7 and no .drop and no entry' "$(( $(spool_n '\.drop$') + $(spool_n '\.obs$') ))" 0
    mkrel
    for shift in 60000 -60000 0; do
        reset_spool
        rm -f "$DB/test-release/before-rename"
        HIMMEL_STATE_TEST_PAUSE=before-rename obs_run >/dev/null 2>&1 &
        pp=$!
        wait_for 10 sh -c "ls '$DB/spool'/*.tmp >/dev/null 2>&1"
        t="$(ls -d "$DB/spool"/*.tmp | head -n 1)"
        if [ "$shift" != 0 ]; then
            hi="$(sed -n 's/.*"hi":\([0-9]*\),.*/\1/p' "$t/meta.json")"
            sed -i "s/\"hi\":$hi,/\"hi\":$((hi + shift)),/" "$t/meta.json"  # gnu-ok: the chief kit is Linux-only
        fi
        release before-rename
        wait "$pp" 2>/dev/null
        if [ "$shift" = 0 ]; then
            same 'TK7 the unmodified case admits its entry' "$(spool_n '\.obs$')" 1
        else
            same "TK7 a staged hi moved by $shift ms: not admitted, the .tmp/ is gone" "$(spool_n '\.tmp$')|$(spool_n '\.obs$')" '0|0'
            ok "TK7 one drop with reason clock naming its scopes (shift $shift)" "$(grep -l '"reason":"clock".*prs:o/n' "$DB/spool/"*.drop >/dev/null 2>&1 && [ "$(spool_n '\.drop$')" = 1 ] && echo 1 || echo 0)"
        fi
    done
    gate_off
    drained
fi

if want_row TK9; then
    echo "# TK9 the final-drain race"
    fresh_db
    mkrel
    PAUSED="$DB/test-release/after-final-check.paused"
    rm -f "$DB/test-release/after-final-check" "$PAUSED"
    HIMMEL_STATE_TEST_PAUSE=after-final-check obs_run >/dev/null 2>&1
    wait_for 40 test -e "$PAUSED"
    for k in 1 2 3 4; do
        sleep 1.3
        obs_run >/dev/null 2>&1
        wait_for 20 skips_are "$k"
        same "TK9 round $k: the launch exited 75 and recorded one more skip (a skip file, or one already imported)" "$(skip_total)" "$k"
        same "TK9 round $k: the entry waits while the holder is paused" "$(spool_n '\.obs$')" 1
        rm -f "$PAUSED"
        release after-final-check
        if [ "$k" -le 3 ]; then
            wait_for 40 test -e "$PAUSED"
            same "TK9 round $k: the relaunch applied the entry with no further tick" "$(spool_n '\.obs$')" 0
        else
            drained
        fi
    done
    same 'TK9 with the cap of 3 relaunches spent, the fourth entry stays in the spool' "$(spool_n '\.obs$')" 1
    sleep 1.3
    obs_run >/dev/null 2>&1
    wait_for 60 no_obs_left
    drained
    same "TK9 the next tick's launch applies it" "$(spool_n '\.obs$')" 0
    metrics_json="$(st metrics --since "$(ago 600)" --json)"
    same 'TK9 metrics reports exactly the skip count (four launches exited 75)' "$(printf '%s' "$metrics_json" | "$REAL_NODE" -e 'console.log(JSON.parse(require("fs").readFileSync(0)).skips)')" 4
    same 'TK9 metrics discards equal the discards by reason recorded in ingest_obs' \
        "$(printf '%s' "$metrics_json" | "$REAL_NODE" -e 'const d=JSON.parse(require("fs").readFileSync(0)).discards;console.log(Object.keys(d).sort().map(k=>k+"="+d[k]).join(","))')" \
        "$(q "SELECT why || '=' || count(DISTINCT obs) FROM ingest_obs WHERE phase='discarded' GROUP BY why ORDER BY why" | tr '\n' ',' | sed 's/,$//')"
fi

mk_path_without() {
    local d f dir="$1" tool="$2"
    mkdir -p "$dir"
    local -a pd
    IFS=: read -r -a pd <<<"$PATH"
    for d in "${pd[@]}"; do
        [ -d "$d" ] && [ "$d" != "$W/bin" ] && [ "$d" != "${HIMMEL_SUITE_SHIM_DIR:-}" ] || continue
        for f in "$d"/*; do [ -x "$f" ] && [ "${f##*/}" != "$tool" ] && [ ! -e "$dir/${f##*/}" ] && ln -s "$f" "$dir/${f##*/}"; done
    done
    return 0
}
iso_plus() { date -u -d "+$1 sec" +%Y-%m-%dT%H:%M:%S.000Z; }
mono_plus() { echo "$(cat /proc/sys/kernel/random/boot_id):$(( $(upcs) + $1 * 100 ))"; }
last_obs_dir() { ls -d "$DB/spool"/*.obs 2>/dev/null | sort | tail -n 1; }
meta_of() { sed -n "s/.*\"$2\":\\([0-9]*\\),.*/\\1/p" "$1/meta.json"; }
meta_str() { sed -n "s/.*\"$2\":\"\\([^\"]*\\)\".*/\\1/p" "$1/meta.json"; }
healthy_tick() {
    local n0
    n0="$(q "SELECT count(*) FROM ingest_obs WHERE phase='assessed' AND scope LIKE 'queue:%'")"
    run_tick "$1"
    wait_for 180 more_assessed "$n0"
    drained
}
more_assessed() {
    local n; n="$(q "SELECT count(*) FROM ingest_obs WHERE phase='assessed' AND scope LIKE 'queue:%'")"
    [ "${n:-0}" -gt "${1:-0}" ]
}
queue_fresh_at_plus() {
    HIMMEL_STATE_NOW="$(iso_plus "$1")" HIMMEL_STATE_MONO="$(mono_plus "$1")" st shadow-status --json | "$REAL_NODE" -e 'const s=JSON.parse(require("fs").readFileSync(0));console.log(s.pairs.filter(p=>p.scope.startsWith("queue:")).map(p=>p.fresh).join(",")+"|"+s.clean_days)'
}
MARK_PATH_CMD='printf "%s\n" "$0" > "$TK_MARK.path"'

if want_row TK6; then
    echo "# TK6 the primary checkout's observe.sh runs from a worktree; the entry holds the queue line only; mono2 follows the doc read"
    fresh_db
    gate_on
    d6="$W/handover/chief6.md"
    printf '%s\n' '# chief' '## Live state' 'queue: N5 live' '## Secrets' 'SECRETTEXT-9f3a' > "$d6"
    printf '#!/usr/bin/env bash\n: > "%s/wt-observe-ran"\n' "$W" > "$WT/scripts/state/observe.sh"
    # shellcheck disable=SC2016
    printf '#!/usr/bin/env bash\n%s\n%s\nexec bash %q "$@"\n' "$MARK_CMD" "$MARK_PATH_CMD" "$OBSERVE_REAL" > "$PRIM/scripts/state/observe.sh"
    rm -f "$W/wt-observe-ran"
    mkdir -p "$W/cap"; rm -rf "$W/cap/"*
    REAL_HOME="$(getent passwd "$(id -un)" | cut -d: -f6)"
    real_db_mtime="$(stat -c %Y "$REAL_HOME/.himmel/state/db" 2>/dev/null || echo absent)"  # gnu-ok: the chief kit is Linux-only
    export STUB_PR_ROWS="$(printf '12\tfeat/a\tfalse\tme\tfalse\t2026-12-01T09:00:00Z\t0\t%s\t2026-11-30T09:00:00Z\tlab1,lab2\n' "$HEX40" | sed 's/\t/\\t/g; s/$/\\n/')"
    DOC="$d6" run_tick "$W/tk6"
    export STUB_PR_ROWS="$(pr_row 12 a | sed 's/\t/\\t/g; s/$/\\n/')"
    ok "TK6 the primary checkout's observe.sh ran (its marker names its path)" "$([ "$(cat "$W/tk6.mark.path" 2>/dev/null)" = "$PRIM/scripts/state/observe.sh" ] && echo 1 || echo 0)"
    ok "TK6 the worktree's observe.sh did not run" "$([ ! -e "$W/wt-observe-ran" ] && echo 1 || echo 0)"
    e="$(last_obs_dir)"
    if [ -n "$e" ]; then
        same 'TK6 the entry holds the queue line' "$(cat "$e/queue.line")" 'queue: N5 live'
        same 'TK6 no other doc text is in the entry' "$(grep -r -l SECRETTEXT "$e" | wc -l)" 0
        same 'TK6 the labels column is empty' "$(awk -F'\t' '{ print NF ":" $10 }' "$e/prs.tsv")" '10:'
        same 'TK6 the entry names the requested doc' "$(meta_str "$e" doc)" "$d6"
    else
        fail 'TK6 the tick spooled an entry'
    fi
    same 'TK6 the real ~/.himmel state root was not touched' "$(stat -c %Y "$REAL_HOME/.himmel/state/db" 2>/dev/null || echo absent)" "$real_db_mtime"  # gnu-ok: the chief kit is Linux-only
    cp "$OBSERVE_REAL" "$PRIM/scripts/state/observe.sh"
    cp "$SRC/scripts/state/observe.sh" "$WT/scripts/state/observe.sh" 2>/dev/null
    reset_spool
    ln -s "$d6" "$W/handover/link6.md"
    obs_run --doc "$W/handover/link6.md" >/dev/null 2>&1
    e="$(last_obs_dir)"
    same 'TK6 a symlinked doc: doc_read error' "$(meta_str "$e" doc_read)" error
    same 'TK6 a symlinked doc: the entry still carries the requested doc' "$(meta_str "$e" doc)" "$W/handover/link6.md"
    reset_spool
    { printf '## Live state\nqueue: N5 live\n'; head -c $((5 * 1024 * 1024)) /dev/zero | tr '\0' 'x'; printf '\n'; } > "$W/handover/big6.md"
    obs_run --doc "$W/handover/big6.md" >/dev/null 2>&1
    e="$(last_obs_dir)"
    same 'TK6 a 5 MiB doc: doc_read error' "$(meta_str "$e" doc_read)" error
    same 'TK6 a 5 MiB doc: the entry still carries the requested doc' "$(meta_str "$e" doc)" "$W/handover/big6.md"
    REAL_GETENT="$(command -v getent)"; REAL_STAT="$(command -v stat)"; REAL_AWK="$(command -v awk)"
    SHIMBIN="$W/shimbin"; mkdir -p "$SHIMBIN"
    cat > "$SHIMBIN/getent" <<SHIM
#!/usr/bin/env bash
sleep 0.5
"$REAL_GETENT" "\$@"; rc=\$?
read -r u _ </proc/uptime; echo "getent \${u/./}" >> "\$SHIMLOG"
exit \$rc
SHIM
    cat > "$SHIMBIN/stat" <<SHIM
#!/usr/bin/env bash
last="\${*: -1}"
if [ "\$last" = "\$SHIM_DOC" ]; then
    sleep 0.5
    out="\$("$REAL_STAT" "\$@")"; rc=\$?
    printf '%s\n' "\$out"
    read -r u _ </proc/uptime; echo "stat \$* | \$out | \${u/./}" >> "\$SHIMLOG"
    exit \$rc
fi
exec "$REAL_STAT" "\$@"
SHIM
    cat > "$SHIMBIN/awk" <<SHIM
#!/usr/bin/env bash
"$REAL_AWK" "\$@"; rc=\$?
read -r u _ </proc/uptime; echo "awk \${u/./} \$(printf '%s' "\$*" | cut -c1-100)" >> "\$SHIMLOG"
exit \$rc
SHIM
    chmod +x "$SHIMBIN/"*
    place_run() {
        local doc="$1" op="$PATH" pp
        reset_spool; mkrel
        rm -f "$DB/test-release/before-tmp" "$DB/test-release/before-tmp.paused"
        : > "$W/shim.log"
        PATH="$SHIMBIN:$PATH" SHIMLOG="$W/shim.log" SHIM_DOC="$doc" HIMMEL_STATE_TEST_PAUSE=before-tmp obs_run --doc "$doc" >/dev/null 2>&1 &
        pp=$!
        PATH="$op"
        wait_for 30 test -e "$DB/test-release/before-tmp.paused"
        sleep 0.2
        t_pause="$(upcs)"
        release before-tmp
        wait "$pp" 2>/dev/null
    }
    place_run "$W/handover/big6.md"
    e="$(last_obs_dir)"
    getent_cs="$(sed -n 's/^getent \([0-9]*\)$/\1/p' "$W/shim.log" | head -n 1)"
    stat_line="$(grep '^stat ' "$W/shim.log" | head -n 1)"
    stat_cs="${stat_line##* }"
    same 'TK6 the 5 MiB case ran the failing path: exactly one doc stat call' "$(grep -c '^stat ' "$W/shim.log")" 1
    ok 'TK6 its logged size is over 4 MiB' "$([ "$(grep '^stat ' "$W/shim.log" | awk -F' [|] ' '{ n = split($2, a, "|"); print a[3] }')" -gt 4194304 ] 2>/dev/null && echo 1 || echo 0)"
    same 'TK6 the entry carries doc_read error' "$(meta_str "$e" doc_read)" error
    m1="$(meta_of "$e" mono1)"; m2="$(meta_of "$e" mono2)"
    ok 'TK6 mono1 < the getent exit < the doc stat exit <= mono2 <= the time read at the pause' \
        "$([ "$m1" -lt "$((10#$getent_cs))" ] && [ "$((10#$getent_cs))" -lt "$((10#$stat_cs))" ] && [ "$((10#$stat_cs))" -le "$m2" ] && [ "$m2" -le "$t_pause" ] && echo 1 || echo 0)"
    place_run "$d6"
    e="$(last_obs_dir)"
    stat_cs="$(grep '^stat ' "$W/shim.log" | head -n 1)"; stat_cs="${stat_cs##* }"
    awk_cs="$(grep '^awk .*queue:' "$W/shim.log" | head -n 1 | cut -d' ' -f2)"
    m2="$(meta_of "$e" mono2)"
    same 'TK6 a healthy doc reads ok' "$(meta_str "$e" doc_read)" ok
    ok 'TK6 mono2 is at least the exit times of the doc stat call and of the awk call that extracted the queue line' \
        "$([ -n "$awk_cs" ] && [ "$m2" -ge "$((10#$stat_cs))" ] && [ "$m2" -ge "$((10#$awk_cs))" ] && echo 1 || echo 0)"
    gate_off
    drained
fi

if want_row TK10; then
    echo "# TK10 termination on both sides of the admission boundary"
    mk_path_without "$W/nosetsid" setsid
    fresh_db
    set_observe real
    healthy_tick "$W/tk10a"
    HIMMEL_STATE_TEST_FAULT=before-tmp run_tick "$W/tk10b"
    sleep 1
    same 'TK10 before-tmp: the spool is unchanged, no marker' "$(ls -A "$DB/spool" | tr '\n' ' ')" ''
    same 'TK10 before-tmp: the pair goes stale after 15 minutes' "$(queue_fresh_at_plus 960)" 'false|0'
    HIMMEL_STATE_TEST_FAULT=before-rename run_tick "$W/tk10c"
    sleep 1
    same 'TK10 before-rename: a .tmp/ is left' "$(spool_n '\.tmp$')" 1
    HIMMEL_STATE_NOW="$(iso_plus 660)" obs_run >/dev/null 2>&1
    wait_for 30 qhas "SELECT 1 FROM open_gaps"
    drained
    ok 'TK10 the next admission after 10 minutes expired it into a tmp-expired drop whose ingest opened a gap' "$([ -n "$(q 'SELECT 1 FROM open_gaps')" ] && [ "$(spool_n '\.tmp$')" = 0 ] && echo 1 || echo 0)"  # vacuous-path-ok: PATH was restored before this assertion
    same 'TK10 and clean_days reads 0' "$(HIMMEL_STATE_NOW="$(iso_plus 660)" st shadow-status --json | "$REAL_NODE" -e 'console.log(JSON.parse(require("fs").readFileSync(0)).clean_days)')" 0
    fresh_db
    gate_on
    fill_obs 45
    for i in 1 2 3 4 5; do HIMMEL_STATE_TEST_FAULT=before-rename obs_run >/dev/null 2>&1; done
    same 'TK10 five killed producers leave five .tmp/' "$(spool_n '\.tmp$')" 5
    obs_run >/dev/null 2>&1
    same 'TK10 the 45 entries and the 5 .tmp/ fill the 50 cap: the next entry is dropped' "$(spool_n '\.obs$')" 45
    HIMMEL_STATE_NOW="$(iso_plus 660)" obs_run >/dev/null 2>&1
    same 'TK10 after 10 minutes all five expired into drops' "$(grep -l '"reason":"tmp-expired"' "$DB/spool/"*.drop 2>/dev/null | wc -l)" 5
    same 'TK10 and no .tmp/ is left' "$(spool_n '\.tmp$')" 0
    gate_off
    drained
    fresh_db
    OLDPATH="$PATH"; PATH="$W/nosetsid"; export PATH
    obs_run >/dev/null 2>&1
    PATH="$OLDPATH"; export PATH
    same 'TK10 after the rename (no launch happened): the entry is in the spool' "$(spool_n '\.obs$')" 1
    earlier_dir="$(ls "$DB/spool" | grep '\.obs$' | head -n 1)"
    earlier_obs="${earlier_dir#*-}"; earlier_obs="${earlier_obs%.obs}"
    sleep 1.3
    obs_run >/dev/null 2>&1
    wait_for 40 no_obs_left
    drained
    ok "TK10 the next launch applied the earlier entry" "$([ -n "$earlier_obs" ] && [ "$(q "SELECT count(*) FROM ingest_obs WHERE obs='$earlier_obs' AND scope LIKE 'queue:%'")" -ge 1 ] && [ "$(spool_n '\.obs$')" = 0 ] && echo 1 || echo 0)"
fi

if want_row TK12; then
    echo "# TK12 marker concurrency"
    fresh_db
    set_observe real
    healthy_tick "$W/tk12a"
    mkrel
    rm -f "$DB/test-release/after-claim"
    : > "$DB/spool/overflow"
    HIMMEL_STATE_TEST_PAUSE=after-claim st ingest >/dev/null 2>&1 &
    ing=$!
    wait_for 30 test -e "$DB/spool/overflow.claimed"
    same 'TK12 an ingest paused at after-claim holds overflow.claimed' "$(spool_n '^overflow\.claimed$')" 1
    HIMMEL_STATE_TEST_PAUSE=after-final-check obs_run >/dev/null 2>&1
    same 'TK12 a producer whose lock wait expired created a new plain overflow' "$(spool_n '^overflow$')" 1
    ok 'TK12 a wrapper paused before its exit is seen as alive' "$(wait_for 60 test -e "$DB/test-release/after-final-check.paused" && ! wrapper_gone && echo 1 || echo 0)"
    tk12_drain_done() { : >"$DB/test-release/after-final-check"; wrapper_gone; }
    ok 'TK12 the competing wrapper exited while the reference ingest stayed paused' "$(wait_for 60 test -e "$DB/test-release/after-final-check.paused" && wait_for 60 tk12_drain_done && echo 1 || echo 0)"
    rm -f "$DB/test-release/after-final-check" "$DB/test-release/after-final-check.paused"
    : > "$DB/test-release/after-claim"
    wait "$ing" 2>/dev/null
    rm -f "$DB/test-release/after-claim"
    same 'TK12 on release the claimed overflow was imported and deleted' "$(spool_n '^overflow\.claimed$')" 0
    same 'TK12 the plain one survives' "$(spool_n '^overflow$')" 1
    same 'TK12 one ingest.dropped so far' "$(q "SELECT count(*) FROM events WHERE kind='ingest.dropped'")" 1
    drained
    st ingest >/dev/null 2>&1
    same 'TK12 the next run imports it as a second ingest.dropped' "$(q "SELECT count(*) FROM events WHERE kind='ingest.dropped'")" 2
    same 'TK12 its gap stays open until a later sample' "$(q "SELECT count(*) FROM open_gaps WHERE scope='prs:o/n'")" 1
    sleep 4
    healthy_tick "$W/tk12b"
    same 'TK12 a later healthy sample closes it' "$(q "SELECT count(*) FROM open_gaps WHERE scope='prs:o/n'")" 0
    fresh_db
    max_plain=0; max_claimed=0; killed_ok=1
    for i in 1 2 3; do
        ( set -C; : > "$DB/spool/overflow" ) 2>/dev/null
        HIMMEL_STATE_TEST_FAULT=after-claim st ingest >/dev/null 2>&1
        frc=$?
        p="$(spool_n '^overflow$')"; c="$(spool_n '^overflow\.claimed$')"
        [ "$p" -le 1 ] && [ "$c" -le 1 ] || max_plain=99
        [ "$frc" -ne 0 ] && [ "$c" = 1 ] || killed_ok=0
    done
    ok 'TK12 each faulted ingest was killed and left an overflow.claimed' "$killed_ok"
    ok 'TK12 after every killed run the spool holds at most one plain and one claimed overflow' "$([ "$max_plain" = 0 ] && echo 1 || echo 0)"
    for i in 1 2 3; do st ingest >/dev/null 2>&1; done
    same 'TK12 the final runs left no overflow file' "$(( $(spool_n '^overflow$') + $(spool_n '^overflow\.claimed$') ))" 0
    same 'TK12 each overflow identity was imported exactly once' "$(q "SELECT count(*) - count(DISTINCT source_key) FROM events WHERE kind='ingest.dropped'")" 0
    ok 'TK12 at least one overflow event was imported' "$([ "$(q "SELECT count(*) FROM events WHERE kind='ingest.dropped'")" -ge 1 ] && echo 1 || echo 0)"
    fresh_db
    mkrel
    for i in $(seq 0 97); do : > "$DB/spool/skip.$i"; done
    ( umask 077; : > "$DB/drain.lock" )
    rm -f "$W/dgate.held"
    flock "$DB/drain.lock" bash -c ': > "$1"; exec sleep 25' _ "$W/dgate.held" &
    dl=$!
    wait_for 10 test -e "$W/dgate.held" || fail 'TK12 the drain lock was never taken'
    rm -f "$DB/test-release/after-lease"
    HIMMEL_STATE_TEST_PAUSE=after-lease st ingest >/dev/null 2>&1 &
    ing=$!
    wait_for 10 test -e "$DB/test-release/after-lease.paused" || fail 'TK12 the ingest never took the lease'
    tk12_skips_ready() { [ "$(spool_n '^skip\.[0-9]+$')" -ge "$1" ] && wrapper_gone; }
    tk12_launch() {
        local i pids=()
        for i in 1 2 3 4 5; do obs_run >/dev/null 2>&1 & pids+=("$!"); done
        wait "${pids[@]}" 2>/dev/null
        wait_for 10 tk12_skips_ready "$1" || fail 'TK12 the wrappers did not finish writing skips'
    }
    tk12_launch 100
    same 'TK12 five wrappers whose launches all exit 75 race: exactly 100 skip files exist' "$(spool_n '^skip\.[0-9]+$')" 100
    : > "$DB/test-release/after-lease"
    wait "$ing" 2>/dev/null
    rm -f "$DB/test-release/after-lease"
    same 'TK12 on release the run imported and deleted the skip files it listed' "$(spool_n '^skip\.[0-9]+$')" 0
    same 'TK12 skips counts each once' "$(q "SELECT skips FROM ingest_runs ORDER BY started DESC LIMIT 1")" 100
    tk12_launch 1
    ok 'TK12 the slots refill, at most 100' "$([ "$(spool_n '^skip\.[0-9]+$')" -le 100 ] && [ "$(spool_n '^skip\.[0-9]+$')" -ge 1 ] && echo 1 || echo 0)"
    kill_tree "$dl"
    drained
fi

phase_wait() {
    local f
    while :; do f="${EPOCHREALTIME#*.}"; case "$f" in "$1"*) return 0 ;; esac; sleep 0.002; done
}
ms_of() { local s="${1%.*}" f="${1#*.}"; echo "$((10#$s${f:0:3}))"; }
iso_of_ms() { printf '%s.%03dZ' "$(date -u -d "@$(( $1 / 1000 ))" +%Y-%m-%dT%H:%M:%S)" "$(( $1 % 1000 ))"; }
epoch_ms_of_iso() { local t; t="$(date -u -d "$1" +%s%3N)"; echo "$t"; }
write_drop_at() {
    local at="$1" mono="$2" g name scopes="" s
    shift 2
    g="$(gen_now)"
    for s in "$@"; do scopes="${scopes:+$scopes,}\"$s\""; done
    name="$g-$g-$at-77-abcdef12"
    printf '{"generation":%s,"at":"%s","boot":"%s","mono":%s,"reason":"test","scopes":[%s]}' "$g" "$(iso_of_ms "$at")" "$(cat /proc/sys/kernel/random/boot_id)" "$mono" "$scopes" > "$DB/spool/$name.drop"
    echo "$name"
}
prime_state() {
    local hi
    drained
    fresh_db
    set_observe real
    healthy_tick "$W/prime"
    hi="$(q "SELECT hi FROM scope_obs WHERE scope='prs:o/n'")"
    PRIME_HI="$hi"
    ok 'priming: the priming entry is assessed in the roster' "$([ -n "$(q "SELECT 1 FROM ingest_obs WHERE phase='assessed' AND scope='prs:o/n'")" ] && [ -n "$(q "SELECT 1 FROM ingest_obs WHERE phase='assessed' AND scope LIKE 'queue:%'")" ] && echo 1 || echo 0)"  # vacuous-path-ok: PATH was restored before this assertion
    EPOCH_MS="$(epoch_ms_of_iso "$(q "SELECT value FROM cache_meta WHERE key='epoch'")")"
    while [ "$(nowms)" -lt $((hi + 10200)) ]; do sleep 0.1; done
}
REAL_GIT="$(command -v git)"
mkdir -p "$W/gitshim"
cat > "$W/gitshim/git" <<SHIM
#!/usr/bin/env bash
if [ "\${1:-}" = -C ] && [ "\${2:-}" = "\$SHIM_CK" ] && [ "\${3:-}" = rev-parse ]; then
    sleep 1.7
    echo "\$EPOCHREALTIME \$*" >> "\$SHIM_GITLOG"
fi
exec "$REAL_GIT" "\$@"
SHIM
chmod +x "$W/gitshim/git"

if want_row TK11; then
    echo "# TK11 the hook never crosses the deadline, a TERM-ignoring observe included"
    rm -rf "$DB"
    f="$PRIM/scripts/state/observe.sh"
    # shellcheck disable=SC2016
    printf '#!/usr/bin/env bash\n%s\nprintf "%%s\\n" "$*" > "$TK_MARK.args"\ntrap "" TERM\nsleep 30\n' "$MARK_CMD" > "$f"
    export STUB_PR_SLEEP=2
    run_tick "$W/tk11-ref"
    ref_rc="$(cat "$W/tk11-ref.rc")"
    fresh_db
    export TICK_DEADLINE_SEC=90
    run_tick "$W/tk11-cal"
    read -r cal_start cal_end < "$W/tk11-cal.times"
    ok "TK11 the real tick exits before the calibration deadline" "$([ $(( $(ms_of "$cal_end") - $(ms_of "$cal_start") )) -lt $((TICK_DEADLINE_SEC * 1000)) ] && echo 1 || echo 0)"
    e0="$(sed -n 's/.*--tick-elapsed \([0-9]*\).*/\1/p' "$W/tk11-cal.mark.args")"
    ok 'TK11 the calibration run reached the hook' "$([ -n "$e0" ] && echo 1 || echo 0)"
    sweep() {
        local lbl="$1" elapsed="$2" d ran_n=0 absent_n=0 left_ok=1 e hook_ms t1_ms
        for d in 5 6 7 8; do
            rm -f "$W/tk11-$lbl-$d.mark" "$W/tk11-$lbl-$d.mark.args"
            export TICK_DEADLINE_SEC="$d"
            TK_SCRIPT="$SUT" TK_ELAPSED="$elapsed" BASH_ENV="$W/tk11-clock" run_tick "$W/tk11-$lbl-$d"
            if [ -f "$W/tk11-$lbl-$d.mark" ]; then
                ran_n=$((ran_n + 1))
                e="$(sed -n 's/.*--tick-elapsed \([0-9]*\).*/\1/p' "$W/tk11-$lbl-$d.mark.args")"
                same "TK11 $lbl D=$d: the fixed clock reached the hook" "$e" "$elapsed"
                [ $((d - e)) -ge 5 ] || left_ok=0
                hook_ms="$(hook_started_ms "$W/tk11-$lbl-$d")"
                read -r _ t1 < "$W/tk11-$lbl-$d.times"; t1_ms="$(ms_of "$t1")"
                ok "TK11 $lbl D=$d: from hook entry to the tick's exit is at most 3.5 s (with the TERM-deaf child killed by its 1 s grace)" "$([ $((t1_ms - hook_ms)) -le 3500 ] && echo 1 || echo 0)"
                ok "TK11 $lbl D=$d: the tick exits before its deadline" "$([ "$((t1_ms - hook_ms))" -lt $(((d - elapsed) * 1000)) ] && echo 1 || echo 0)"
                ok "TK11 $lbl D=$d: the streams were final at hook entry" "$(streams_final_equal "$W/tk11-$lbl-$d" && echo 1 || echo 0)"
            else
                absent_n=$((absent_n + 1))
            fi
            same "TK11 $lbl D=$d: exit status equals the no-DB run" "$(cat "$W/tk11-$lbl-$d.rc")" "$ref_rc"
        done
        same "TK11 $lbl: only deadlines with at least 5 s left run" "$absent_n:$ran_n" "$elapsed:$((4 - elapsed))"
        ok "TK11 $lbl: whenever the hook ran, at least 5 s of the deadline remained" "$([ "$left_ok" = 1 ] && echo 1 || echo 0)"
        ok "TK11 $lbl: with less than 5 s left the hook did not run (some deadline in the sweep skipped it)" "$([ "$absent_n" -ge 1 ] && echo 1 || echo 0)"
        ok "TK11 $lbl: some deadline in the sweep ran the hook" "$([ "$ran_n" -ge 1 ] && echo 1 || echo 0)"
    }
    printf '%s\n' 'if [ "$0" = "$TK_SCRIPT" ]; then unset SECONDS; SECONDS="$TK_ELAPSED"; fi' > "$W/tk11-clock"
    sweep fixed 2
    sweep adverse 3
    unset STUB_PR_SLEEP TICK_DEADLINE_SEC
    set_observe real
    drained
fi

if want_row TK13; then
    echo "# TK13 window provenance with a delayed anchor, the assessor reached"
    GATE_DRAIN=1
    prime_state
    mkrel
    attempts=0; r6_ok=0
    while [ "$attempts" -lt 3 ] && [ "$r6_ok" = 0 ]; do
        attempts=$((attempts + 1))
        reset_spool
        gate_on
        : > "$GHLOG"; : > "$W/gitshim.log"
        phase_wait 02
        t_start="$(nowms)"
        PATH="$W/gitshim:$PATH" SHIM_CK="$WT/scripts/handover/chief-kit" SHIM_GITLOG="$W/gitshim.log" run_tick "$W/tk13"
        read_ms="$(ms_of "$(head -n 1 "$GHLOG")")"
        e="$(last_obs_dir)"
        if [ -z "$e" ]; then gate_off; continue; fi
        lo="$(meta_of "$e" lo)"; hi="$(meta_of "$e" hi)"; el="$(meta_of "$e" elapsed)"
        r6=$((hi - (el + 1) * 1000))
        if [ "$r6" -gt "$read_ms" ]; then r6_ok=1; else gate_off; fi
    done
    ok 'TK13 the r6 bound hi - (--tick-elapsed + 1) s is strictly after the read' "$r6_ok"
    same 'TK13 exactly one delayed git -C <chief-kit> rev-parse' "$(wc -l < "$W/gitshim.log")" 1
    ok 'TK13 the entry lo is at or before both the recorded start and the read' "$([ "$lo" -le "$t_start" ] && [ "$lo" -le "$read_ms" ] && echo 1 || echo 0)"
    ok 'TK13 the entry lo is after the priming hi and the epoch' "$([ "$lo" -gt "$PRIME_HI" ] && [ "$lo" -gt "$EPOCH_MS" ] && echo 1 || echo 0)"
    ok 'TK13 hi is after the read' "$([ "$hi" -gt "$read_ms" ] && echo 1 || echo 0)"
    at_ms=$(( (read_ms + r6) / 2 ))
    mono_at=$(( $(upcs) - ($(nowms) - at_ms) / 10 ))
    write_drop_at "$at_ms" "$mono_at" "queue:$DOC" >/dev/null
    closes0="$(q "SELECT count(*) FROM events WHERE kind='shadow.gap-close'")"
    drained
    gate_off
    st ingest >/dev/null 2>&1
    same "TK13 the entry's ingest_obs phase is assessed" "$(q "SELECT phase FROM ingest_obs WHERE scope='queue:$DOC' ORDER BY lo DESC LIMIT 1")" assessed
    same "TK13 the queue assessment has last_ok = the entry's lo and ok 0" "$(q "SELECT last_ok || '|' || ok FROM assessment WHERE scope='queue:$DOC'")" "$(iso_of_ms "$lo")|0"
    same 'TK13 the owned gap has until = the drop at' "$(q "SELECT until FROM open_gaps WHERE scope='queue:$DOC'")" "$(iso_of_ms "$at_ms")"
    same 'TK13 no shadow.gap-close was appended' "$(q "SELECT count(*) FROM events WHERE kind='shadow.gap-close'")" "$closes0"
    sleep 3
    healthy_tick "$W/tk13b"
    same 'TK13 a later healthy tick (no shim) closes the gap' "$(q "SELECT count(*) FROM open_gaps WHERE scope='queue:$DOC'")" 0
    GATE_DRAIN=""
fi

if want_row TK15; then
    echo "# TK15 a forward wall-clock step before the observer"
    GATE_DRAIN=1
    prime_state
    mkrel
    reset_spool
    rm -f "$DB/test-release/before-tmp" "$DB/test-release/before-tmp.paused"
    gate_on
    : > "$GHLOG"
    HIMMEL_STATE_NOW="$(iso_plus 600)" HIMMEL_STATE_TEST_PAUSE=before-tmp run_tick "$W/tk15" &
    tpid=$!
    wait_for 60 test -e "$DB/test-release/before-tmp.paused"
    read_ms="$(ms_of "$(head -n 1 "$GHLOG")")"
    at_ms="$(nowms)"; mono_at="$(upcs)"
    write_drop_at "$at_ms" "$mono_at" "queue:$DOC" >/dev/null
    release before-tmp
    wait "$tpid" 2>/dev/null
    e="$(last_obs_dir)"
    m0="$(meta_of "$e" mono0)"; lo="$(meta_of "$e" lo)"
    ok "TK15 the entry's mono0 precedes the drop's witness" "$([ "$m0" -lt "$mono_at" ] && echo 1 || echo 0)"
    ok "TK15 the entry's lo is not after the read plus 10 minutes" "$([ "$lo" -le $((read_ms + 600000)) ] && echo 1 || echo 0)"
    ok "TK15 the entry's lo is later than the drop's at (the stepped clock)" "$([ "$lo" -gt "$at_ms" ] && echo 1 || echo 0)"
    drained
    mv "$e" "$W/held-entry"
    gate_off
    st ingest >/dev/null 2>&1
    ok 'TK15 the drop was imported and opened a gap on queue:<doc>' "$([ "$(q "SELECT count(*) FROM open_gaps WHERE scope='queue:$DOC'")" = 1 ] && echo 1 || echo 0)"
    mv "$W/held-entry" "$e"
    HIMMEL_STATE_NOW="$(iso_plus 610)" st ingest >/dev/null 2>&1
    same "TK15 the entry is assessed" "$(q "SELECT phase FROM ingest_obs WHERE scope='queue:$DOC' ORDER BY lo DESC LIMIT 1")" assessed
    same 'TK15 the queue:<doc> row has ok 0' "$(q "SELECT ok FROM assessment WHERE scope='queue:$DOC'")" 0
    same 'TK15 and its gap stays open although the entry lo is later than the drop at' "$(q "SELECT count(*) FROM open_gaps WHERE scope='queue:$DOC'")" 1
    same 'TK15 prs:o/n is renewed with ok_mono = mono0' "$(q "SELECT ok_mono FROM assessment WHERE scope='prs:o/n'")" "$m0"
    boot="$(cat /proc/sys/kernel/random/boot_id)"
    fresh_false="$(HIMMEL_STATE_NOW="$(iso_of_ms $((lo + 840000)))" HIMMEL_STATE_MONO="$boot:$((m0 + 90100))" st shadow-status --json | "$REAL_NODE" -e 'const s=JSON.parse(require("fs").readFileSync(0));console.log(s.pairs.filter(p=>p.scope==="prs:o/n").map(p=>p.fresh).join(","))')"
    same 'TK15 shadow-status 14 minutes after lo but 15 minutes and 1 s after mono0 reads prs:o/n fresh false' "$fresh_false" false
    sleep 3
    HIMMEL_STATE_NOW="$(iso_plus 600)" healthy_tick "$W/tk15b"
    same 'TK15 a later healthy tick under the same stepped clock closes the gap' "$(q "SELECT count(*) FROM open_gaps WHERE scope='queue:$DOC'")" 0
    GATE_DRAIN=""
fi

if want_row TK14; then
    echo "# TK14 bounds across generations through the real T path"
    : > "$TICKET_STATUS_STATE_DIR/status-events.jsonl"; chmod 600 "$TICKET_STATUS_STATE_DIR/status-events.jsonl"
    mkdir -p -m 700 "$TICKET_STATUS_STATE_DIR/workers" "$HIMMEL_JIRA_MIRROR" "$W/home/.himmel/state/holds"
    printf -- '---\nkey: "%s-1"\nstatus: "To Do"\nstatusCategory: "To Do"\nlabels: []\nlinks:\n  blocks: []\n---\n\n# %s-1: s\n' "$fx_kp" "$fx_kp" > "$HIMMEL_JIRA_MIRROR/$fx_kp-1.md"
    portable_touch_ago 60 "$HIMMEL_JIRA_MIRROR/$fx_kp-1.md"
    printf '{"lastSync":"%s","total":1,"project":"HIMMEL"}' "$(ago 5)" > "$HIMMEL_JIRA_MIRROR/.cursor.json"; chmod 600 "$HIMMEL_JIRA_MIRROR/.cursor.json"
    fresh_db
    st disable >/dev/null 2>&1
    st enable >/dev/null 2>&1
    HIMMEL_STATE_NOW="$(ago 100)" st ingest >/dev/null 2>&1
    set_observe real
    healthy_tick "$W/tk14a"
    st ingest >/dev/null 2>&1
    same 'TK14 the roster holds the six scopes' "$(q "SELECT scope FROM roster WHERE state='required' ORDER BY scope" | tr '\n' ' ')" "holds-register jira-mirror:HIMMEL prs:o/n queue:$DOC status-log workers "
    same 'TK14 all six are assessed' "$(q "SELECT count(*) FROM assessment WHERE ok=1")" 6
    same 'TK14 and gap-free' "$(q "SELECT count(*) FROM open_gaps")" 0
    g2="$(gen_now)"
    mkrel
    for i in $(seq 0 99); do : > "$DB/spool/skip.$i"; done
    : > "$DB/spool/overflow"
    for i in $(seq 498); do
        printf '{"generation":%s,"at":"%s","boot":"%s","mono":%s,"reason":"test","scopes":["queue:%s"]}' "$g2" "$(ago 0)" "$(cat /proc/sys/kernel/random/boot_id)" "$(upcs)" "$DOC" > "$DB/spool/$g2-$g2-5-$i-cccccccc.drop"
    done
    mkdir -m 700 "$DB/spool/$g2-$g2-1000-1-dddddddd.obs"
    rm -f "$DB/test-release/after-lease"
    HIMMEL_STATE_TEST_PAUSE=after-lease st ingest >/dev/null 2>&1 &
    holder=$!
    wait_for 30 qhas "SELECT 1 FROM ingest_runs WHERE ended IS NULL"
    st disable >/dev/null 2>&1
    ok 'TK14 disable committed and its purge was left to the next run' "$([ "$(spool_n '^2-.*\.drop$')" = 498 ] && echo 1 || echo 0)"
    st enable >/dev/null 2>&1
    g3="$(gen_now)"
    same 'TK14 enable created generation 3' "$g3" 3
    seq3="$(cut -d' ' -f2 "$DB/active")"
    enable3_id="$(q "SELECT max(id) FROM events WHERE kind='state.enable'")"
    enable3_ts="$(q "SELECT ts FROM events WHERE id=$enable3_id")"
    bounds_ok() {
        [ "$(( $(spool_n '\.obs$') + $(spool_n '\.tmp$') ))" -le 50 ] && [ "$(( $(spool_n '\.drop$') + $(ls -A "$DB/spool" | grep -c '^\..*drop\.tmp$') ))" -le 500 ] \
            && [ "$(spool_n '^overflow$')" -le 1 ] && [ "$(spool_n '^overflow\.claimed$')" -le 1 ] && [ "$(spool_n '^skip\.[0-9]+$')" -le 100 ]
    }
    big_rows 600 "$W/rows600.tsv"
    ( umask 077; : > "$DB/drain.lock" )
    flock "$DB/drain.lock" sleep 60 &
    dl=$!
    sleep 0.2
    OBS_ROWS="$W/rows600.tsv" obs_run >/dev/null 2>&1
    d3="$(ls "$DB/spool" | grep '^3-.*\.drop$' | head -n 1)"
    d3_at="$(sed -n 's/.*"at":"\([^"]*\)".*/\1/p' "$DB/spool/$d3")"
    ok 'TK14 the generation-3 producer admitted a drop (the 499th)' "$([ -n "$d3" ] && [ "$(spool_n '\.drop$')" = 499 ] && echo 1 || echo 0)"
    ok 'TK14 bounds hold after D3' "$(bounds_ok && echo 1 || echo 0)"
    cp "$DB/active" "$W/active.keep"
    printf '2 %s\n' "$seq3" > "$DB/active"
    for i in 1 2 3; do OBS_ROWS="$W/rows600.tsv" obs_run >/dev/null 2>&1 & done
    sleep 0.5
    cp "$W/active.keep" "$DB/active"
    for i in 1 2 3 4 5 6; do OBS_ROWS="$W/rows600.tsv" obs_run >/dev/null 2>&1 & done
    wait $(jobs -p | grep -v -e "^$dl$" -e "^$holder$") 2>/dev/null
    sleep 1
    ok 'TK14 the spool stays within every bound after the race' "$(bounds_ok && echo 1 || echo 0)"
    same 'TK14 500 drops at most' "$(spool_n '\.drop$')" 500
    kill_tree "$dl"
    : > "$DB/test-release/after-lease"
    wait "$holder" 2>/dev/null
    rm -f "$DB/test-release/after-lease"
    drained
    st ingest --json > "$W/tk14.ingest.json" 2>&1
    same 'TK14 no generation-2 drop or entry is left' "$(spool_n '^2-')" 0
    ok 'TK14 the generation-2 drops and entries were counted as wrong-generation' "$([ "$(q "SELECT coalesce(sum(json_extract(discarded, '\$.\"wrong-generation\"')),0) FROM ingest_runs")" -ge 499 ] && echo 1 || echo 0)"
    same 'TK14 no ingest.dropped event names a generation-2 drop' "$(q "SELECT count(*) FROM events WHERE kind='ingest.dropped' AND source_key LIKE 'drop:2-%'")" 0
    same 'TK14 the overflow was imported once' "$(q "SELECT count(*) FROM events WHERE kind='ingest.dropped' AND source_key LIKE 'overflow:%'")" 1
    same "TK14 its covers start at the generation-3 enable time" "$(q "SELECT json_extract(body, '\$.covers[0]') FROM events WHERE kind='ingest.dropped' AND source_key LIKE 'overflow:%'")" "$enable3_ts"
    same 'TK14 it opened gaps on exactly the PR and queue scopes' "$(q "SELECT scope FROM open_gaps ORDER BY scope" | tr '\n' ' ')" "prs:o/n queue:$DOC "
    same 'TK14 no ingest.dropped names status-log, workers, holds-register or jira-mirror' "$(q "SELECT count(*) FROM events WHERE kind='ingest.dropped' AND (body LIKE '%status-log%' OR body LIKE '%workers%' OR body LIKE '%holds-register%' OR body LIKE '%jira-mirror%')")" 0
    same 'TK14 those four scopes got a first-coverage gap-open and gap-close each' "$(q "SELECT count(*) FROM events WHERE id > $enable3_id AND kind IN ('shadow.gap-open','shadow.gap-close') AND subject IN ('status-log','workers','holds-register','jira-mirror:HIMMEL')")" 8
    same 'TK14 D3 appended one ingest.dropped with its source_key' "$(q "SELECT count(*) FROM events WHERE kind='ingest.dropped' AND source_key='drop:${d3%.drop}'")" 1
    same 'TK14 whose covers are [at, at]' "$(q "SELECT json_extract(body, '\$.covers[0]') = json_extract(body, '\$.covers[1]') FROM events WHERE source_key='drop:${d3%.drop}'")" 1
    ovl_end="$(q "SELECT json_extract(body, '\$.covers[1]') FROM events WHERE kind='ingest.dropped' AND source_key LIKE 'overflow:%'")"
    want_until="$ovl_end"
    [ "$(epoch_ms_of_iso "$d3_at")" -le "$(epoch_ms_of_iso "$ovl_end")" ] || want_until="$d3_at"
    same "TK14 the owned gap on queue:<doc> has until = the later of the overflow's covers end and D3's at" "$(q "SELECT until FROM open_gaps WHERE scope='queue:$DOC'")" "$want_until"
    same 'TK14 every skip is counted once' "$(q "SELECT coalesce(sum(skips),0) FROM ingest_runs")" 100
fi

for row in ${TK_ROWS:-}; do
    case "$ran_rows" in *" $row "*) ;; *) fail "TK_ROWS names $row, which no row in this suite runs" ;; esac
done

if [ "$fails" -eq 0 ]; then
    printf '%s\n' 'PASS - test-tick-state-db.sh'
    exit 0
fi
printf '%s\n' 'Failed rows:'
printf '  %s\n' "${failed_rows[@]}"
printf 'FAIL - test-tick-state-db.sh (%s failure(s))\n' "$fails"
exit 1
