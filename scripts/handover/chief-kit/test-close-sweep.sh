#!/usr/bin/env bash
# scripts/handover/chief-kit/test-close-sweep.sh - suite: close-sweep.sh, the one
# batched sweep that digests, reaps and prunes closed workers with at most one
# PR list call per repo.
#
# Platform guard: bash 3.2+ (flock or its perl fallback, /proc or ps/lsof via lib/proc-query.sh; git 2.38+ for merge-tree --write-tree).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SWEEP="$HERE/close-sweep.sh"
ROOT="$(cd "$HERE/../../.." && pwd)"
REAL_GIT="$(command -v git)"
# shellcheck source=../../lib/proc-query.sh
. "$ROOT/scripts/lib/proc-query.sh" || exit 1
# shellcheck source=../../lib/flock.sh
. "$ROOT/scripts/lib/flock.sh" || exit 1

W="$(mktemp -d "${TMPDIR:-/tmp}/close-sweep-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
W="$(cd "$W" && pwd -P)" || exit 1
PIDS=""
LOCK_DOCS=""
# shellcheck disable=SC2317,SC2329  # invoked indirectly via `trap cleanup EXIT`
cleanup() {
    local p d
    for p in $PIDS; do kill "$p" 2>/dev/null; done
    for d in $LOCK_DOCS; do bash "$ROOT/scripts/handover/queue-lock.sh" release "$d" >/dev/null 2>&1; done
    rm -rf "$W"
}
trap cleanup EXIT
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_TERMINAL_PROMPT=0 GIT_ALLOW_PROTOCOL=file

pass=0; fails=0
ok()   { echo "  PASS: $1"; pass=$((pass+1)); }
bad()  { echo "  FAIL: $1"; [ $# -lt 2 ] || printf '    %s\n' "$2"; fails=$((fails+1)); }
check()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "[$2] != [$3]"; fi; }
contains() { if grep -q -F -e "$3" <<< "$2"; then ok "$1"; else bad "$1" "output does not contain [$3]: $2"; fi; }
lacks()    { if grep -q -F -e "$3" <<< "$2"; then bad "$1" "output contains [$3]: $2"; else ok "$1"; fi; }
exists()   { if [ -e "$2" ]; then ok "$1"; else bad "$1" "$2 is missing"; fi; }
absent()   { if [ ! -e "$2" ]; then ok "$1"; else bad "$1" "$2 still exists"; fi; }
count_to() { local i=1; while [ "$i" -le "$1" ]; do echo "$i"; i=$((i + 1)); done; }
njson()    { local f n=0; for f in "$1"/*.json; do [ -f "$f" ] && n=$((n + 1)); done; echo "$n"; }
lines()    { if [ -s "$1" ]; then grep -c . "$1"; else echo 0; fi; }

now() { date +%s; }
g() { local d="$1"; shift; "$REAL_GIT" -C "$d" "$@"; }

export HOME="$W/home"; mkdir -p "$HOME"
cd "$W" || exit 1
# shellcheck source=scripts/lib/testlib-fixture-root-guard.sh
# shellcheck disable=SC1091
. "$ROOT/scripts/lib/testlib-fixture-root-guard.sh"
export FRG_CHECK_HOME=1
unset CLAUDE_CONFIG_DIR HIMMEL_INSTALLED_PLUGINS_JSON DEDUPE_PLUGIN_INSTALLS_BIN T3_USERDATA T3CODE_HOME
export HANDOVER_DIR="$W/handovers"; mkdir -p "$HANDOVER_DIR/u/p"
PROJECTS="$W/projects"; mkdir -p "$PROJECTS/-x"

mkdir -p "$W/bin" "$W/stubs" "$W/prcache"
GH_LOG="$W/gh.log"; GIT_LOG="$W/git.log"; ORDER_LOG="$W/order.log"; DIGEST_LOG="$W/digest.log"
REAP_LOG="$W/reap.log"; CAPTURE_LOG="$W/capture.log"; PRCACHE_LOG="$W/prcache.log"; CLEAN_LOG="$W/clean.log"
FAKE_REMOTE_HEADS="$W/remote-heads"
export GH_LOG GIT_LOG ORDER_LOG DIGEST_LOG REAP_LOG CAPTURE_LOG PRCACHE_LOG CLEAN_LOG FAKE_REMOTE_HEADS W
export PRCACHE_DIR="$W/prcache"

cat > "$W/bin/gh" <<'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$GH_LOG"
exit 1
STUB
cat > "$W/bin/git" <<STUB
#!/usr/bin/env bash
echo "\$PWD|\$*" >> "\$GIT_LOG"
all=" \$* "
if [ -n "\${GIT_REFUSE:-}" ]; then
    case "\$all" in *" worktree remove "*|*" branch -D "*|*" branch -d "*) echo "wrapper: refused" >&2; exit 97 ;; esac
fi
case "\$all" in
    *" fetch "*)
        echo "ORDER fetch" >> "\$ORDER_LOG"
        if [ -n "\${FETCH_HOOK:-}" ] && [ -f "\$FETCH_HOOK" ]; then bash "\$FETCH_HOOK"; fi
        if [ -n "\${REAL_FETCH:-}" ]; then exec "$REAL_GIT" "\$@"; fi
        [ -z "\${FETCH_FAIL:-}" ] || exit 1
        exit 0 ;;
    *" ls-remote "*)
        for last in "\$@"; do :; done
        b="\${last#refs/heads/}"
        if [ -f "\$FAKE_REMOTE_HEADS" ]; then
            while read -r hb hsha; do
                if [ "\$hb" = "\$b" ]; then printf '%s\trefs/heads/%s\n' "\$hsha" "\$hb"; fi
            done < "\$FAKE_REMOTE_HEADS"
        fi
        exit 0 ;;
esac
exec "$REAL_GIT" "\$@"
STUB
cat > "$W/stubs/digest.sh" <<'STUB'
#!/usr/bin/env bash
n=$(grep -c . "$DIGEST_LOG" 2>/dev/null || true)
if [ -n "${DIGEST_KILL_AT:-}" ] && [ "$((${n:-0} + 1))" -eq "$DIGEST_KILL_AT" ]; then
    targets=""; p=$$
    while [ "${p:-0}" -gt 1 ]; do
        if ps -ww -o args= -p "$p" 2>/dev/null | grep -q 'close-sweep.sh --drain'; then targets="$targets $p"; fi
        p=$(ps -o ppid= -p "$p" | tr -d ' ')
    done
    for p in $targets; do kill -9 "$p"; done
    sleep 5
fi
echo "ORDER digest" >> "$ORDER_LOG"
for a in "$@"; do printf '[%s]' "$a"; done >> "$DIGEST_LOG"
echo >> "$DIGEST_LOG"
[ -z "${DIGEST_SLEEP:-}" ] || sleep "$DIGEST_SLEEP"
echo "digest=ok fails=0 classes=0"
STUB
cat > "$W/stubs/reap.sh" <<'STUB'
#!/usr/bin/env bash
for a in "$@"; do printf '[%s]' "$a"; done >> "$REAP_LOG"
echo >> "$REAP_LOG"
exit 0
STUB
cat > "$W/stubs/capture.sh" <<'STUB'
#!/usr/bin/env bash
echo "ORDER capture" >> "$ORDER_LOG"
{ cat; echo; } >> "$CAPTURE_LOG"
exit 0
STUB
cat > "$W/stubs/burn.sh" <<'STUB'
#!/usr/bin/env bash
echo "ORDER cost" >> "$ORDER_LOG"
echo "worker-burn x calls=3 compactions=0 out=10 cache-read=5 cache-create=2 input=7 cost-eq=1.5 unknown-model-calls=0 end"
STUB
cat > "$W/stubs/wt.sh" <<'STUB'
#!/usr/bin/env bash
echo "ORDER prcache" >> "$ORDER_LOG"
nwo=$(git remote get-url origin | sed -E 's#^https://github.com/##; s#\.git$##')
echo "$PWD|$nwo|$*" >> "$PRCACHE_LOG"
[ -z "${PRCACHE_FAIL:-}" ] || exit 1
rows="$PRCACHE_DIR/$(printf '%s' "$nwo" | tr '/' '_').rows"
printf '# nwo=%s\n# scope=all\n' "${PRCACHE_NWO:-$nwo}"
n=0
if [ -f "$rows" ]; then cat "$rows"; n=$(grep -c . "$rows"); fi
printf '# complete rows=%s\n' "$n"
STUB
cat > "$W/stubs/clean.sh" <<'STUB'
#!/usr/bin/env bash
echo "$PWD|$*" >> "$CLEAN_LOG"
last="${!#}"
[ -f "$last" ] && echo "clean-stub: cache file exists" >> "$CLEAN_LOG"
exit 0
STUB
chmod +x "$W/bin/gh" "$W/bin/git" "$W"/stubs/*.sh
export PATH="$W/bin:$PATH"
export WORKER_SESSION_DIGEST_STEP_BIN="$W/stubs/digest.sh" TMP_REAP_BIN="$W/stubs/reap.sh" END_SESSION_WIKI_BIN="$W/stubs/capture.sh"
export WORKER_SESSION_BURN_BIN="$W/stubs/burn.sh" WORKER_SESSION_COST_LEDGER="$W/cost.jsonl" WORKTREE_SH_BIN="$W/stubs/wt.sh"
export CLOSE_SWEEP_PID_WAIT=0

( : ) & GONE_PID=$!; wait "$GONE_PID" 2>/dev/null

reset_logs() { rm -f "$GH_LOG" "$GIT_LOG" "$ORDER_LOG" "$DIGEST_LOG" "$REAP_LOG" "$CAPTURE_LOG" "$PRCACHE_LOG" "$CLEAN_LOG" "$FAKE_REMOTE_HEADS" "$W"/prcache/*.rows; unset DIGEST_KILL_AT DIGEST_SLEEP FETCH_HOOK FETCH_FAIL REAL_FETCH PRCACHE_FAIL PRCACHE_NWO GIT_REFUSE CLEAN_SH_BIN; }

sweep_under() {
    local p="${1-}" c rw
    case "$p/" in */../*|*/./*) return 1 ;; esac
    case "$p" in "$W"/*) ;; *) return 1 ;; esac
    [ -e "$p" ] || return 0
    c=$(canon_path "$p" 2>/dev/null) || c=$(canon_path "$(dirname "$p")" 2>/dev/null) || return 1
    rw=$(canon_path "$W") || return 1
    case "$c/" in "$rw"/*) ;; *) return 1 ;; esac
}
sweep_guard() {
    local state="${1-}" f repo wt wts
    sweep_under "$state" || { echo "FAIL: sweep state dir [$state] is outside $W" >&2; return 1; }
    sweep_under "$HOME" || { echo "FAIL: HOME [$HOME] is outside $W" >&2; return 1; }
    for f in "$state"/pending/*.json "$state"/failed/*.json; do
        [ -f "$f" ] || continue
        repo=$(jq -r '.repo // ""' "$f") || return 1
        [ -z "$repo" ] || frg_check "$W" "$repo" || return 1
        wts=$(jq -r '.worktrees // ""' "$f") || return 1
        while IFS= read -r wt; do
            [ -z "$wt" ] && continue
            sweep_under "$wt" || { echo "FAIL: record worktree [$wt] is outside $W" >&2; return 1; }
        done <<< "$wts"
    done
}
mk_repo() {
    local repo="${1-}"
    frg_check_new "$W" "$repo" || exit 1
    if ! { "$REAL_GIT" init -q -b main "$repo" >/dev/null \
        && frg_check "$W" "$repo" \
        && g "$repo" config user.email t@test.com \
        && g "$repo" config user.name t \
        && g "$repo" config commit.gpgsign false \
        && g "$repo" config core.hooksPath /dev/null \
        && g "$repo" config maintenance.auto false \
        && g "$repo" remote add origin "https://github.com/$2.git" \
        && seq 1 30 | sed 's/^/l/' > "$repo/a.txt" \
        && echo b > "$repo/b.txt" \
        && g "$repo" add -A \
        && g "$repo" commit -q -m base \
        && BASE=$(g "$repo" rev-parse HEAD) \
        && g "$repo" update-ref refs/remotes/origin/main "$BASE" \
        && mkdir -p "$repo/.claude/worktrees" "$repo/.git/info" \
        && echo ".claude/" >> "$repo/.git/info/exclude"; }; then
        echo "FAIL: mk_repo $repo failed" >&2
        exit 1
    fi
}
mk_wt() {
    g "$1" worktree add -q "$1/.claude/worktrees/$2" -b "$3" "$BASE" >/dev/null 2>&1
    printf '%s\n' "$1/.claude/worktrees/$2"
}
wt_commit() {
    printf '%s\n' "$3" > "$1/$2"
    g "$1" add -A
    g "$1" commit -q -m "wip $2"
    g "$1" rev-parse HEAD
}
squash_main() {
    g "$1" merge --squash -q "$2" >/dev/null 2>&1
    g "$1" commit -q -m "$3"
    g "$1" update-ref refs/remotes/origin/main "$(g "$1" rev-parse HEAD)"
}
push_ref() {
    g "$1" update-ref "refs/remotes/origin/$2" "$3"
    echo "$2 $3" >> "$FAKE_REMOTE_HEADS"
}
list_row() { printf '%s\t%s\t%s\t%s\n' "$2" "$3" "$4" "$5" >> "$PRCACHE_DIR/$(printf '%s' "$1" | tr '/' '_').rows"; }
mk_doc() {
    mkdir -p "$(dirname "$1")"
    {
        printf -- '---\nresume_cwd: %s\n---\n# worker\n' "$(printf '%s\n' "$2" | head -n 1)"
        printf '%s\n' "$2" | while IFS= read -r p; do [ -z "$p" ] || printf 'worktree %s\n' "\`$p\`"; done
        printf '## Results (newest at the bottom)\n- 10:00 LIVE - go\n'
        if [ -n "${3:-}" ]; then printf -- '- 10:30 READY %s %s GREEN\n' "$3" "$4"; fi
    } > "$1"
}
mk_rec() {
    local state="$1" k="$2" doc="$3" wt="$4" repo="$5" pid="${6:-$GONE_PID}" ps="${7:-}" closed="${8:-$(now)}" sid
    sid="${9:-$(printf '4670c3a0-0000-4000-8000-%012d' "$k")}"
    mkdir -p "$state/pending"
    jq -n --arg doc "$doc" --arg label "N$k" --argjson pid "$pid" --arg ps "$ps" --arg sid "$sid" --arg wt "$wt" \
        --arg repo "$repo" --argjson closed "$closed" --arg pd "$PROJECTS" \
        '{doc:$doc,label:$label,pid:$pid,proc_start:$ps,sid:$sid,transcript:"",names:"",config_dir:"",projects_dir:$pd,worktrees:$wt,repo:$repo,predecessor:0,named_successor:"",closed_at:$closed,sweeps_seen:0}' \
        > "$state/pending/$(printf '%010d' "$closed")-N$k.json"
}
proc_start_of() { proc_start "$1"; }
rec_file() { local f; for f in "$1"/done/*-"$2".json "$1"/failed/*-"$2".json "$1"/pending/*-"$2".json; do [ -f "$f" ] && { printf '%s\n' "$f"; return; }; done; }
rec_field() { jq -r --arg f "$3" '.[$f] // ""' "$(rec_file "$1" "$2")" 2>/dev/null; }
rec_where() { local f; f=$(rec_file "$1" "$2"); if [ -n "$f" ]; then basename "$(dirname "$f")"; else echo none; fi; }
run_sweep() { sweep_guard "$1" || exit 1; CLOSE_SWEEP_STATE_DIR="$1" bash "$SWEEP" --drain > "$W/sweep.out" 2>&1; }
sweep_out() { cat "$W/sweep.out" 2>/dev/null; }

build_world() {
    local tag="$1" nm="$2" nn="$3" k br wt tip
    R="$W/repo-$tag"; S="$W/state-$tag"; DD="$W/docs-$tag"; mk_repo "$R" owner/repo
    MERGED_WTS=""; NOWORK_WTS=""
    for k in $(count_to "$nm"); do
        wt=$(mk_wt "$R" "wm$k" "feat$k"); tip=$(wt_commit "$wt" "f$k.txt" "feature $k")
        eval "TIP_$k=$tip"; MERGED_WTS="$MERGED_WTS $wt"
    done
    for k in $(count_to "$nm"); do squash_main "$R" "feat$k" "feat: $k (#$((100 + k)))"; done
    for k in $(count_to "$nm"); do
        wt="$R/.claude/worktrees/wm$k"; eval "tip=\$TIP_$k"
        mk_doc "$DD/ACME-9-N$k-sweep-2026-11-10.md" "$wt" "$((100 + k))" "$tip"
        mk_rec "$S" "$k" "$DD/ACME-9-N$k-sweep-2026-11-10.md" "$wt" "$R"
    done
    for k in $(count_to "$nn"); do
        br="nw$k"; wt=$(mk_wt "$R" "wn$k" "$br"); NOWORK_WTS="$NOWORK_WTS $wt"
        mk_doc "$DD/ACME-9-N$((nm + k))-sweep-2026-11-10.md" "$wt"
        mk_rec "$S" "$((nm + k))" "$DD/ACME-9-N$((nm + k))-sweep-2026-11-10.md" "$wt" "$R"
    done
}

echo "ROW: 10 records, 2 residue: 1 list call"
reset_logs
build_world a 6 2
wt=$(mk_wt "$R" wr9 push9); tip=$(wt_commit "$wt" g9.txt "pushed, no PR"); push_ref "$R" push9 "$tip"
mk_doc "$DD/ACME-9-N9-sweep-2026-11-10.md" "$wt"; mk_rec "$S" 9 "$DD/ACME-9-N9-sweep-2026-11-10.md" "$wt" "$R"
wt10=$(mk_wt "$R" wr10 open10); tip10=$(wt_commit "$wt10" h10.txt "open PR"); push_ref "$R" open10 "$tip10"
mk_doc "$DD/ACME-9-N10-sweep-2026-11-10.md" "$wt10" 900 "$tip10"; mk_rec "$S" 10 "$DD/ACME-9-N10-sweep-2026-11-10.md" "$wt10" "$R"
list_row owner/repo owner/repo open10 open "$tip10"
rc=0; run_sweep "$S" || rc=$?
check "10 records: the drain returns 0" "$rc" "0"
check "10 records, 2 residue: exactly 1 list call" "$(lines "$PRCACHE_LOG")" "1"
check "10 records: the list call ran from the repo" "$(cut -d'|' -f1 "$PRCACHE_LOG" 2>/dev/null | head -n 1)" "$R"
for k in 1 2 3 4 5 6; do absent "10 records: merged-local worktree $k pruned" "$R/.claude/worktrees/wm$k"; done
for k in 1 2; do absent "10 records: no-work worktree $k pruned" "$R/.claude/worktrees/wn$k"; done
absent "10 records: residue pushed-no-PR worktree pruned (R6)" "$R/.claude/worktrees/wr9"
exists "10 records: residue open-PR worktree kept (R1)" "$R/.claude/worktrees/wr10"
check "10 records: all ten leave pending/" "$(njson "$S/done")/$(njson "$S/pending")" "10/0"
nd=0; for k in 1 2 3 4 5 6 7 8 9 10; do case "$(rec_field "$S" "N$k" digest)" in digest=*) nd=$((nd + 1)) ;; esac; done
check "every record of the 10 carries a digest= result in done/" "$nd" "10"
check "the 10 records were digested once each" "$(lines "$DIGEST_LOG")" "10"
check "10 records: the gh log is empty" "$(lines "$GH_LOG")" "0"
check "10 records: the open-PR record is kept, not failed" "$(rec_where "$S" N10)/$(rec_field "$S" N10 prune)" "done/kept"

echo "ROW: 10 records, no residue: 0 list calls"
reset_logs
build_world b 6 4
run_sweep "$S"
check "10 records, no residue: 0 list calls" "$(lines "$PRCACHE_LOG")" "0"
left=0; for k in 1 2 3 4 5 6; do [ -d "$R/.claude/worktrees/wm$k" ] && left=$((left + 1)); done
for k in 1 2 3 4; do [ -d "$R/.claude/worktrees/wn$k" ] && left=$((left + 1)); done
check "10 records, no residue: every worktree pruned" "$left" "0"
check "10 records, no residue: the gh log is empty" "$(lines "$GH_LOG")" "0"

echo "ROW: two repos, each with residue: 1 list call per repo (R16 adopter)"
reset_logs
RA="$W/repo-ta"; RB="$W/repo-tb"; S="$W/state-two"; DD="$W/docs-two"
mk_repo "$RA" owner/repo; wta=$(mk_wt "$RA" wa pusha); tipa=$(wt_commit "$wta" a1.txt "A"); push_ref "$RA" pusha "$tipa"
mk_repo "$RB" adopt/other; wtb=$(mk_wt "$RB" wb openb); tipb=$(wt_commit "$wtb" b1.txt "B"); push_ref "$RB" openb "$tipb"
mk_doc "$DD/ACME-9-N1-sweep-2026-11-10.md" "$wta"; mk_rec "$S" 1 "$DD/ACME-9-N1-sweep-2026-11-10.md" "$wta" "$RA"
mk_doc "$DD/ACME-9-N2-sweep-2026-11-10.md" "$wtb" 77 "$tipb"; mk_rec "$S" 2 "$DD/ACME-9-N2-sweep-2026-11-10.md" "$wtb" "$RB"
list_row adopt/other adopt/other openb open "$tipb"
run_sweep "$S"
check "two repos, each with residue: 2 list calls" "$(lines "$PRCACHE_LOG")" "2"
check "two repos: one call ran from each repo" "$(cut -d'|' -f1 "$PRCACHE_LOG" 2>/dev/null | sort | tr '\n' ' ')" "$(printf '%s\n%s\n' "$RA" "$RB" | sort | tr '\n' ' ')"
contains "two repos: the adopter's list was read with its own nwo" "$(cat "$PRCACHE_LOG" 2>/dev/null)" "|adopt/other|" # read-sink-ok: a log the suite itself created under its own scratch dir
absent "two repos: the himmel-side pushed worktree pruned" "$wta"
exists "adopter repo: the adopter's open-PR worktree is kept" "$wtb"

echo "ROW: every prune is worktree.sh prune --only <wt> --only-allow-unmerged --pr-cache <file> from the record's repo (I3)"
reset_logs
export CLEAN_SH_BIN="$W/stubs/clean.sh" GIT_REFUSE=1
build_world c 1 1
wt=$(mk_wt "$R" wr3 push3); tip=$(wt_commit "$wt" g3.txt "p"); push_ref "$R" push3 "$tip"
mk_doc "$DD/ACME-9-N3-sweep-2026-11-10.md" "$wt"; mk_rec "$S" 3 "$DD/ACME-9-N3-sweep-2026-11-10.md" "$wt" "$R"
RC2="$W/repo-c2"; mk_repo "$RC2" adopt/two; wt2=$(mk_wt "$RC2" w2 nw9)
mk_doc "$DD/ACME-9-N4-sweep-2026-11-10.md" "$wt2"; mk_rec "$S" 4 "$DD/ACME-9-N4-sweep-2026-11-10.md" "$wt2" "$RC2"
run_sweep "$S"
check "I3: one clean.sh call per record" "$(grep -c '^/' "$CLEAN_LOG" 2>/dev/null)" "4"
for k in 1 2 3; do
    case $k in 1) w="$R/.claude/worktrees/wm1"; rp="$R" ;; 2) w="$R/.claude/worktrees/wn1"; rp="$R" ;; 3) w="$wt"; rp="$R" ;; esac
    contains "I3: the call for $w is from its repo with the exact argv" "$(cat "$CLEAN_LOG")" "$rp|--only $w --only-allow-unmerged --pr-cache $S/"
done
contains "I3: the adopter record is pruned from the adopter repo" "$(cat "$CLEAN_LOG")" "$RC2|--only $wt2 --only-allow-unmerged --pr-cache $S/"
contains "I3: the cache file existed when clean.sh ran" "$(cat "$CLEAN_LOG")" "clean-stub: cache file exists" # read-sink-ok: a log the suite itself created under its own scratch dir
check "I3: the sweep ran no git worktree remove and no git branch -D" "$(grep -cE ' worktree remove | branch -D | branch -d ' "$GIT_LOG" 2>/dev/null)" "0"
reset_logs

echo "ROW: delete rules, merged proof with gh stubbed to fail (R1 R2 R5 R6 R7 R8 R15 R17)"
reset_logs
R="$W/repo-d"; S="$W/state-d"; DD="$W/docs-d"; mk_repo "$R" owner/repo
w_m=$(mk_wt "$R" m m-br); t_m=$(wt_commit "$w_m" fm.txt "m")
w_r2=$(mk_wt "$R" r2 r2-br); h_r2=$(wt_commit "$w_r2" f2.txt "r2")
w_r7=$(mk_wt "$R" r7 r7-br); t_r7=$(wt_commit "$w_r7" f7.txt "r7")
w_r8=$(mk_wt "$R" r8 r8-br); t_r8=$(wt_commit "$w_r8" f8.txt "r8")
w_r17=$(mk_wt "$R" r17 r17-br)
setline() { sed "${2}s/.*/$3/" "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }
setline "$w_r17/a.txt" 2 "H-two"; echo c > "$w_r17/c17.txt"; g "$w_r17" add -A; g "$w_r17" commit -q -m "r17 head"; t_r17=$(g "$w_r17" rev-parse HEAD)
g "$R" checkout -q -b h2 "$BASE"; setline "$R/a.txt" 2 "H2-two"; echo c > "$R/c17.txt"; g "$R" add -A; g "$R" commit -q -m "rewritten head"; h2_tip=$(g "$R" rev-parse HEAD)
g "$R" checkout -q main
squash_main "$R" m-br "feat: m (#301)"; squash_main "$R" r2-br "feat: r2 (#302)"; squash_main "$R" r7-br "feat: r7 (#307)"
squash_main "$R" r8-br "feat: r8 (#308)"; squash_main "$R" h2 "feat: r17 (#317)"
wt_commit "$w_r2" after.txt "one commit past the READY head" >/dev/null
echo staged >> "$w_r7/f7.txt"; g "$w_r7" add f7.txt
echo notes > "$w_r8/notes-forgotten.txt"
w_r1=$(mk_wt "$R" r1 r1-br); t_r1=$(wt_commit "$w_r1" f1.txt "r1"); push_ref "$R" r1-br "$t_r1"
w_r5=$(mk_wt "$R" r5 r5-br); wt_commit "$w_r5" f5a.txt "5a" >/dev/null; wt_commit "$w_r5" f5b.txt "5b" >/dev/null
w_r6=$(mk_wt "$R" r6 r6-br); t_r6a=$(wt_commit "$w_r6" f6.txt "6a"); push_ref "$R" r6-br "$t_r6a"; wt_commit "$w_r6" f6b.txt "6b" >/dev/null
w_15a=$(mk_wt "$R" r15a r15a-br); w_15b=$(mk_wt "$R" r15b r15b-br)
mk_doc "$DD/ACME-9-N1-sweep-2026-11-10.md" "$w_m" 301 "$t_m"
mk_doc "$DD/ACME-9-N2-sweep-2026-11-10.md" "$w_r2" 302 "$h_r2"
mk_doc "$DD/ACME-9-N3-sweep-2026-11-10.md" "$w_r7" 307 "$t_r7"
mk_doc "$DD/ACME-9-N4-sweep-2026-11-10.md" "$w_r8" 308 "$t_r8"
mk_doc "$DD/ACME-9-N5-sweep-2026-11-10.md" "$w_r17" 317 "$t_r17"
mk_doc "$DD/ACME-9-N6-sweep-2026-11-10.md" "$w_r1" 906 "$t_r1"
mk_doc "$DD/ACME-9-N7-sweep-2026-11-10.md" "$w_r5"
mk_doc "$DD/ACME-9-N8-sweep-2026-11-10.md" "$w_r6"
mk_doc "$DD/ACME-9-N9-sweep-2026-11-10.md" "$(printf '%s\n%s' "$w_15a" "$w_15b")"
n=1; for w in "$w_m" "$w_r2" "$w_r7" "$w_r8" "$w_r17" "$w_r1" "$w_r5" "$w_r6"; do mk_rec "$S" "$n" "$DD/ACME-9-N$n-sweep-2026-11-10.md" "$w" "$R"; n=$((n + 1)); done
mk_rec "$S" 9 "$DD/ACME-9-N9-sweep-2026-11-10.md" "$(printf '%s\n%s' "$w_15a" "$w_15b")" "$R"
list_row owner/repo owner/repo r1-br open "$t_r1"
list_row owner/repo owner/repo r2-br merged "$h_r2"
list_row owner/repo owner/repo r17-br merged "$h2_tip"
run_sweep "$S"
absent "merged proof with gh stubbed to fail: the merged-local worktree is pruned" "$w_m"
exists "R1 open PR: kept" "$w_r1"
exists "R2 commit past the merged head: kept" "$w_r2"
exists "R5 no PR, two unpushed commits: kept" "$w_r5"
exists "R6 one unpushed commit past the pushed head: kept" "$w_r6"
exists "R7 merged proof holds, staged edit: kept" "$w_r7"
exists "R8 merged proof holds, untracked notes file: kept" "$w_r8"
exists "R15 two worktrees in the doc: first kept" "$w_15a"
exists "R15 two worktrees in the doc: second kept" "$w_15b"
exists "R17 merge at a rewritten head: kept" "$w_r17"
check "R15 the skip is recorded" "$(rec_field "$S" N9 prune | cut -d: -f1)" "skipped"
check "delete rules: only the open, R2 and R17 and R5/R6 residue went to the list (one call)" "$(lines "$PRCACHE_LOG")" "1"
check "merged proof with gh stubbed to fail: the gh log is empty" "$(lines "$GH_LOG")" "0"
check "delete rules: none of the kept records is in failed/" "$(njson "$S/failed")" "0"

echo "ROW: R10 a successor holds its lock before the sweep: no reap, no prune, digest still runs"
reset_logs
build_world e 1 0
rm -f "$S"/pending/*.json
RES="$HANDOVER_DIR/u/e/ACME-9-N1b-sweep-2026-11-10-RESUME.md"
DOC1="$HANDOVER_DIR/u/e/ACME-9-N1-sweep-2026-11-10.md"
mk_doc "$DOC1" "$R/.claude/worktrees/wm1" 101 "$TIP_1"
mk_doc "$RES" "/nowhere/else"; printf -- '- 10:40 LIVE - resumed\n' >> "$RES"
mk_rec "$S" 1 "$DOC1" "$R/.claude/worktrees/wm1" "$R" >/dev/null
bash "$ROOT/scripts/handover/queue-lock.sh" acquire "$RES" >/dev/null 2>&1; LOCK_DOCS="$LOCK_DOCS $RES"
run_sweep "$S"
exists "R10: the worktree is kept" "$R/.claude/worktrees/wm1"
check "R10: prune and reap are kept-successor" "$(rec_field "$S" N1 prune)/$(rec_field "$S" N1 reap)" "kept-successor/kept-successor"
check "R10: no reap ran" "$(lines "$REAP_LOG")" "0"
check "R10: the digest still ran" "$(lines "$DIGEST_LOG")" "1"
bash "$ROOT/scripts/handover/queue-lock.sh" release "$RES" >/dev/null 2>&1

echo "ROW: successor takes its lock between phase A and phase B"
reset_logs
build_world f 1 0
rm -f "$S"/pending/*.json
RES="$HANDOVER_DIR/u/f/ACME-9-N1b-between-2026-11-10-RESUME.md"
DOC1="$HANDOVER_DIR/u/f/ACME-9-N1-between-2026-11-10.md"
mk_doc "$DOC1" "$R/.claude/worktrees/wm1" 101 "$TIP_1"
mk_doc "$RES" "/nowhere/else"; printf -- '- 10:40 LIVE - resumed\n' >> "$RES"
mk_rec "$S" 1 "$DOC1" "$R/.claude/worktrees/wm1" "$R" >/dev/null
printf '#!/usr/bin/env bash\nbash "%s/scripts/handover/queue-lock.sh" acquire "%s" > "%s/hook.out" 2>&1\n' "$ROOT" "$RES" "$W" > "$W/fetch-hook.sh"
export FETCH_HOOK="$W/fetch-hook.sh"
run_sweep "$S"; LOCK_DOCS="$LOCK_DOCS $RES"
exists "successor between the phases: the worktree is kept" "$R/.claude/worktrees/wm1"
check "successor between the phases: prune=kept-successor" "$(rec_field "$S" N1 prune)" "kept-successor"
check "successor between the phases: the reap ran in phase A (dry run, then apply)" "$(lines "$REAP_LOG")" "2"
bash "$ROOT/scripts/handover/queue-lock.sh" release "$RES" >/dev/null 2>&1
unset FETCH_HOOK

echo "ROW: empty repo field"
reset_logs
build_world g 2 0
wt1="$R/.claude/worktrees/wm1"
first_rec=$(find "$S/pending" -name '*.json' | sort | head -n 1)
jq '.repo = ""' "$first_rec" > "$W/rec.tmp" && mv "$W/rec.tmp" "$first_rec"
run_sweep "$S"
check "empty repo field: prune=skipped-no-repo" "$(rec_field "$S" N1 prune)" "skipped-no-repo"
exists "empty repo field: the worktree is untouched" "$wt1"
absent "empty repo field: the other record is pruned" "$R/.claude/worktrees/wm2"
check "empty repo field: one fetch (the other record's repo)" "$(grep -c -- '--no-write-fetch-head' "$GIT_LOG")" "1"
check "empty repo field: the record still carries its digest" "$(rec_field "$S" N1 digest | cut -c1-7)" "digest="

echo "ROW: pr-cache failure keeps (R12) and a refused cache is kept, not PRUNE-FAILED"
reset_logs
R="$W/repo-h"; S="$W/state-h"; DD="$W/docs-h"; mk_repo "$R" owner/repo
w1=$(mk_wt "$R" h1 hpush); t1=$(wt_commit "$w1" h1.txt "h1"); push_ref "$R" hpush "$t1"
mk_doc "$DD/ACME-9-N1-sweep-2026-11-10.md" "$w1"; mk_rec "$S" 1 "$DD/ACME-9-N1-sweep-2026-11-10.md" "$w1" "$R"
export PRCACHE_FAIL=1
run_sweep "$S"
exists "R12: the worktree is kept" "$w1"
check "R12: prune=kept-unknown" "$(rec_field "$S" N1 prune)" "kept-unknown"
unset PRCACHE_FAIL
rm -rf "$S"; mk_rec "$S" 1 "$DD/ACME-9-N1-sweep-2026-11-10.md" "$w1" "$R"
export PRCACHE_NWO=yotamleo-org/Himmel
run_sweep "$S"
exists "refused cache (rc 2): the worktree is kept" "$w1"
check "refused cache: logged as kept, in done/" "$(rec_where "$S" N1)/$(rec_field "$S" N1 prune | cut -d: -f1)" "done/kept"
lacks "refused cache: not logged as PRUNE-FAILED" "$(sweep_out)" "PRUNE-FAILED"
unset PRCACHE_NWO

echo "ROW: cache files are per run"
reset_logs
export CLEAN_SH_BIN="$W/stubs/clean.sh"
build_world i 1 1
wt=$(mk_wt "$R" wi3 pushi); tip=$(wt_commit "$wt" gi.txt "p"); push_ref "$R" pushi "$tip"
mk_doc "$DD/ACME-9-N3-sweep-2026-11-10.md" "$wt"; mk_rec "$S" 3 "$DD/ACME-9-N3-sweep-2026-11-10.md" "$wt" "$R"
printf '# nwo=owner/repo\n# scope=all\n# complete rows=0\n' > "$S/stale.all"
run_sweep "$S"
check "cache files: the planted stale file is never passed to clean.sh" "$(grep -c 'stale.all' "$CLEAN_LOG")" "0"
check "cache files: nothing but the records, the lock and the stamp remains under the state dir" \
    "$(cd "$S" && find . -type f ! -name '*.json' ! -name sweep.lock ! -name last ! -name stale.all | grep -c .)" "0"
reset_logs

echo "ROW: lock held"
reset_logs
build_world j 1 0
mkdir -p "$S"
himmel_flock "$S/sweep.lock" sleep 6 & HOLDER=$!; PIDS="$PIDS $HOLDER"
sleep 1
t0=$(now); run_sweep "$S"; rc=$?; t1=$(now)
check "lock held: the second drain exits 0" "$rc" "0"
check "lock held: it returns at once" "$([ $((t1 - t0)) -le 3 ] && echo fast || echo slow)" "fast"
check "lock held: it processes nothing" "$(rec_where "$S" N1)/$(lines "$DIGEST_LOG")" "pending/0"
kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null

echo "ROW: two phases"
reset_logs
export CLEAN_SH_BIN="$W/stubs/clean.sh"
build_world k 3 0
wt=$(mk_wt "$R" wk4 pushk); tip=$(wt_commit "$wt" gk.txt "p"); push_ref "$R" pushk "$tip"
mk_doc "$DD/ACME-9-N4-sweep-2026-11-10.md" "$wt"; mk_rec "$S" 4 "$DD/ACME-9-N4-sweep-2026-11-10.md" "$wt" "$R"
run_sweep "$S"
last_a=$(grep -n '^ORDER \(digest\|cost\|capture\)$' "$ORDER_LOG" | tail -n 1 | cut -d: -f1)
first_b=$(grep -n '^ORDER \(fetch\|prcache\)$' "$ORDER_LOG" | head -n 1 | cut -d: -f1)
check "two phases: there are phase A and phase B calls" "$([ -n "$last_a" ] && [ -n "$first_b" ] && echo yes)" "yes"
check "two phases: every digest and cost call is logged before the first fetch or list call" "$([ "${last_a:-99}" -lt "${first_b:-0}" ] && echo yes)" "yes"
reset_logs

echo "ROW: fetch form"
reset_logs
R="$W/repo-m"; S="$W/state-m"; DD="$W/docs-m"; mk_repo "$R" owner/repo
"$REAL_GIT" init -q --bare -b main "$W/m-origin.git"
g "$R" push -q "$W/m-origin.git" main 2>/dev/null
g "$R" config remote.origin.url "$W/m-origin.git"
: > "$R/.git/FETCH_HEAD"; touch -d '2020-01-01 00:00:00' "$R/.git/FETCH_HEAD" # gnu-ok: Linux-only suite
w1=$(mk_wt "$R" m1 mfeat); w2=$(mk_wt "$R" m2 mfeat2)
mk_doc "$DD/ACME-9-N1-sweep-2026-11-10.md" "$w1"; mk_rec "$S" 1 "$DD/ACME-9-N1-sweep-2026-11-10.md" "$w1" "$R"
mk_doc "$DD/ACME-9-N2-sweep-2026-11-10.md" "$w2"; mk_rec "$S" 2 "$DD/ACME-9-N2-sweep-2026-11-10.md" "$w2" "$R"
export REAL_FETCH=1
before=$(stat -c %Y "$R/.git/FETCH_HEAD") # gnu-ok: Linux-only suite (platform guard above)
run_sweep "$S"
fl=$(grep -- '--no-write-fetch-head' "$GIT_LOG")
check "fetch form: one fetch for two records of one repo" "$(printf '%s\n' "$fl" | grep -c .)" "1"
contains "fetch form: carries core.hooksPath=/dev/null" "$fl" "core.hooksPath=/dev/null"
contains "fetch form: carries --prune --quiet origin" "$fl" "--prune --quiet --no-write-fetch-head origin"
contains "fetch form: is run against the repo" "$fl" "-C $R"
check "fetch form: the primary's FETCH_HEAD mtime is unchanged" "$(stat -c %Y "$R/.git/FETCH_HEAD")" "$before" # gnu-ok: Linux-only suite
unset REAL_FETCH
reset_logs

echo "ROW: --status"
S="$W/state-st"; mkdir -p "$S/pending" "$S/failed" "$S/done"
echo '{}' > "$S/pending/1-N1.json"; echo '{}' > "$S/pending/2-N2.json"; echo '{}' > "$S/failed/3-N3.json"; echo '{}' > "$S/done/4-N4.json"; echo 1700000000 > "$S/last"
snap_before=$(cd "$S" && find . -type f -o -type d | sort | tr '\n' ' '; cksum "$S"/pending/* "$S/last")
sweep_guard "$S" || exit 1
out=$(CLOSE_SWEEP_STATE_DIR="$S" bash "$SWEEP" --status 2>&1); rc=$?
check "--status prints pending, failed and last" "$out" "close-sweep: pending=2 failed=1 last=1700000000"
check "--status exits 0" "$rc" "0"
snap_after=$(cd "$S" && find . -type f -o -type d | sort | tr '\n' ' '; cksum "$S"/pending/* "$S/last")
check "--status writes nothing" "$snap_after" "$snap_before"
sweep_guard "$W/no-such-state" || exit 1
check "--status on a missing state dir" "$(CLOSE_SWEEP_STATE_DIR="$W/no-such-state" bash "$SWEEP" --status 2>&1)" "close-sweep: pending=0 failed=0 last=0"
absent "--status creates no state dir" "$W/no-such-state"

echo "ROW: capture and cost, claimed-elsewhere"
reset_logs
S="$W/state-cc"; DD="$W/docs-cc"
SID=4670c3a0-1111-4000-8000-000000000001
printf '{"type":"x","cwd":"/x","sessionId":"%s"}\n' "$SID" > "$PROJECTS/-x/$SID.jsonl"
mk_doc "$DD/ACME-9-N1-sweep-2026-11-10.md" ""; mk_rec "$S" 1 "$DD/ACME-9-N1-sweep-2026-11-10.md" "" "" "$GONE_PID" "" "$(now)" "$SID"
run_sweep "$S"
check "capture: the transcript is found by session id and captured once" "$(grep -c '"transcript_path"' "$CAPTURE_LOG")" "1"
contains "capture: the payload names the transcript, session and reason" "$(cat "$CAPTURE_LOG")" "\"session_id\": \"$SID\"" # read-sink-ok: a log the suite itself created under its own scratch dir
contains "capture: reason worker-close" "$(cat "$CAPTURE_LOG")" "worker-close" # read-sink-ok: a log the suite itself created under its own scratch dir
check "capture: recorded as ok" "$(rec_field "$S" N1 capture)" "ok"
check "cost: one ledger row for the session" "$(grep -c "\"session\":\"$SID\"" "$WORKER_SESSION_COST_LEDGER")" "1"
S="$W/state-cc2"
mk_rec "$S" 1 "$DD/ACME-9-N1-sweep-2026-11-10.md" "" "" "$GONE_PID" "" "$(now)" "$SID"
slug="$(printf '%s' "$SID" | tr -c 'A-Za-z0-9_-' '_')-$(printf '%s' "$SID" | cksum | awk '{print $1}')"
mkdir -p "$HOME/.claude/logs/end-session-wiki/captured/$slug"
run_sweep "$S"
check "capture: a taken slot is logged capture=claimed-elsewhere" "$(rec_field "$S" N1 capture)" "claimed-elsewhere"
check "capture: the capture helper is not called when the slot is taken" "$(grep -c '"transcript_path"' "$CAPTURE_LOG")" "1"
check "cost: a second record of the same session adds no ledger row" "$(grep -c "\"session\":\"$SID\"" "$WORKER_SESSION_COST_LEDGER")" "1"
rm -rf "$HOME/.claude/logs/end-session-wiki/captured/$slug"
reset_logs

echo "ROW: a sweep killed after record 4 and re-run digests 5 to 10 once, 1 to 4 not again"
reset_logs
S="$W/state-kill"; DD="$W/docs-kill"
for k in 1 2 3 4 5 6 7 8 9 10; do mk_doc "$DD/ACME-9-N$k-sweep-2026-11-10.md" ""; mk_rec "$S" "$k" "$DD/ACME-9-N$k-sweep-2026-11-10.md" "" "" "$GONE_PID" "" "$(( $(now) - 100 + k ))"; done
export DIGEST_KILL_AT=5
run_sweep "$S"
unset DIGEST_KILL_AT
check "kill: the first sweep digested 4 records before it was killed" "$(lines "$DIGEST_LOG")" "4"
check "kill: all ten are still pending" "$(njson "$S/pending")" "10"
run_sweep "$S"
check "kill: the re-run digests 5 to 10, 1 to 4 not again (10 calls in all)" "$(lines "$DIGEST_LOG")" "10"
check "kill: each session was digested exactly once" "$(grep -o '\[4670c3a0-0000-4000-8000-[0-9]*\]' "$DIGEST_LOG" | sort | uniq -c | awk '{print $1}' | sort -u | tr '\n' ' ')" "1 "
check "kill: all ten end in done/ with a digest" "$(njson "$S/done")" "10"
for _i in $(seq 1 150); do pgrep -f "$W/stubs/digest.sh" >/dev/null || break; sleep 0.1; done
check "kill: the killed digest stub's delayed write has landed before the next row" "$(pgrep -f "$W/stubs/digest.sh" >/dev/null && echo running || echo exited)" "exited"
reset_logs

echo "ROW: a failed prune is logged and does not stop the drain"
reset_logs
cat > "$W/stubs/clean-fail.sh" <<'STUB'
#!/usr/bin/env bash
echo "ERR clean-garden: boom"
exit 1
STUB
chmod +x "$W/stubs/clean-fail.sh"
export CLEAN_SH_BIN="$W/stubs/clean-fail.sh"
build_world r 2 0
rc=0; run_sweep "$S" || rc=$?
check "failed prune: the drain returns 0" "$rc" "0"
check "failed prune: both records are in failed/" "$(njson "$S/failed")/$(njson "$S/pending")" "2/0"
check "failed prune: PRUNE-FAILED is logged for each" "$(sweep_out | grep -c 'close-sweep: PRUNE-FAILED')" "2"
contains "failed prune: the helper output is logged" "$(sweep_out)" "ERR clean-garden: boom"
reset_logs

echo "ROW: a prune that fails after the worktree is gone still drops its plugin rows"
reset_logs
cat > "$W/stubs/clean-fail-gone.sh" <<'STUB'
#!/usr/bin/env bash
case "$2" in *wm1) rm -rf "$2" ;; esac
echo "ERR clean-garden: boom"
exit 1
STUB
chmod +x "$W/stubs/clean-fail-gone.sh"
export CLEAN_SH_BIN="$W/stubs/clean-fail-gone.sh"
build_world plg 2 0
export HIMMEL_INSTALLED_PLUGINS_JSON="$W/installed_plugins-plg.json"
jq -n --arg a "$R/.claude/worktrees/wm1" --arg b "$R/.claude/worktrees/wm2" --arg live "$R" \
    '{version:2,plugins:{"p@himmel":[{scope:"user",installPath:"/x"},{scope:"project",projectPath:$a},{scope:"local",projectPath:$a},{scope:"project",projectPath:$b},{scope:"project",projectPath:$live}]}}' \
    > "$HIMMEL_INSTALLED_PLUGINS_JSON"
rc=0; run_sweep "$S" || rc=$?
check "failed prune, path gone: the drain returns 0" "$rc" "0"
check "failed prune, path gone: both records are in failed/" "$(njson "$S/failed")/$(njson "$S/pending")" "2/0"
check "failed prune, path gone: no project/local row names the removed worktree" "$(jq -r --arg a "$R/.claude/worktrees/wm1" '[.plugins[][] | select(.projectPath == $a)] | length' "$HIMMEL_INSTALLED_PLUGINS_JSON")" "0"
exists "failed prune, path kept: the other worktree is still on disk" "$R/.claude/worktrees/wm2"
check "failed prune, path kept: the other worktree's row stays" "$(jq -r --arg b "$R/.claude/worktrees/wm2" '[.plugins[][] | select(.projectPath == $b)] | length' "$HIMMEL_INSTALLED_PLUGINS_JSON")" "1"
check "failed prune: the user row and the live path's row stay" "$(jq -r '[.plugins[][] | select(.scope == "user" or .projectPath == "'"$R"'")] | length' "$HIMMEL_INSTALLED_PLUGINS_JSON")" "2"
unset HIMMEL_INSTALLED_PLUGINS_JSON
export CLEAN_SH_BIN="$W/stubs/clean-fail.sh"
reset_logs

echo "ROW: a record with no repo and a gone worktree still drops its plugin rows"
reset_logs
S="$W/state-norepo"; DD="$W/docs-norepo"; GW="$W/gone-wt/.claude/worktrees/wx"; LW="$W/live-wt/.claude/worktrees/wy"
mkdir -p "$LW"
mk_doc "$DD/ACME-9-N1-sweep-2026-11-10.md" ""
mk_rec "$S" 1 "$DD/ACME-9-N1-sweep-2026-11-10.md" "$GW"$'\n'"$LW" ""
export HIMMEL_INSTALLED_PLUGINS_JSON="$W/installed_plugins-n.json"
jq -n --arg a "$GW" --arg live "$LW" \
    '{version:2,plugins:{"p@himmel":[{scope:"project",projectPath:$a},{scope:"project",projectPath:$live}]}}' > "$HIMMEL_INSTALLED_PLUGINS_JSON"
run_sweep "$S"
check "no repo: the record is skipped-no-repo" "$(rec_field "$S" N1 prune)" "skipped-no-repo"
check "no repo: the gone worktree's row is dropped, the existing folder's row stays" "$(jq -r '[.plugins[][].projectPath] | join(",")' "$HIMMEL_INSTALLED_PLUGINS_JSON")" "$LW"
unset HIMMEL_INSTALLED_PLUGINS_JSON
reset_logs

echo "ROW: a record naming several worktrees drops the rows of the gone ones only"
reset_logs
RM="$W/repo-multi"; S="$W/state-multi"; DD="$W/docs-multi"; GW="$W/gone-wt2/.claude/worktrees/wx"; LW="$W/live-wt2/.claude/worktrees/wy"
mk_repo "$RM" owner/repo; mkdir -p "$LW"
mk_doc "$DD/ACME-9-N1-sweep-2026-11-10.md" ""
mk_rec "$S" 1 "$DD/ACME-9-N1-sweep-2026-11-10.md" "$GW"$'\n'"$LW" "$RM"
export HIMMEL_INSTALLED_PLUGINS_JSON="$W/installed_plugins-m.json"
jq -n --arg a "$GW" --arg live "$LW" \
    '{version:2,plugins:{"p@himmel":[{scope:"project",projectPath:$a},{scope:"project",projectPath:$live}]}}' > "$HIMMEL_INSTALLED_PLUGINS_JSON"
run_sweep "$S"
check "several worktrees: the record is skipped:worktrees=2" "$(rec_field "$S" N1 prune)" "skipped:worktrees=2"
check "several worktrees: the gone worktree's row is dropped, the existing folder's row stays" "$(jq -r '[.plugins[][].projectPath] | join(",")' "$HIMMEL_INSTALLED_PLUGINS_JSON")" "$LW"
unset HIMMEL_INSTALLED_PLUGINS_JSON
reset_logs

echo "ROW: a record that cannot be saved stays in pending/"
reset_logs
build_world s 1 0
chmod 555 "$S/pending"
if ( : > "$S/pending/.probe" ) 2>/dev/null; then
    rm -f "$S/pending/.probe"; chmod 755 "$S/pending"
    echo "  SKIP: unsaved record: this user can write a mode-555 directory (root), so the row cannot be built here"
else
    rc=0; run_sweep "$S" || rc=$?
    chmod 755 "$S/pending"
    check "unsaved record: the drain returns 0" "$rc" "0"
    check "unsaved record: it stays in pending/" "$(rec_where "$S" N1)" "pending"
    contains "unsaved record: the failure is logged" "$(sweep_out)" "left in pending/"
    lacks "unsaved record: it is never logged as moved" "$(sweep_out)" "-> done"
fi

echo "ROW: pid stays alive"
reset_logs
S="$W/state-alive"; DD="$W/docs-alive"
sleep 300 & LP=$!; PIDS="$PIDS $LP"; ps=$(proc_start_of "$LP")
mk_doc "$DD/ACME-9-N1-sweep-2026-11-10.md" ""; mk_rec "$S" 1 "$DD/ACME-9-N1-sweep-2026-11-10.md" "" "" "$LP" "$ps"
sweep_guard "$S" || exit 1
rc=0; timeout 60 env CLOSE_SWEEP_STATE_DIR="$S" bash "$SWEEP" --drain > "$W/sweep.out" 2>&1 || rc=$? # gnu-ok: Linux-only suite
check "pid alive: the first drain returns" "$rc" "0"
check "pid alive: left in pending/ with sweeps_seen=1" "$(rec_where "$S" N1)/$(rec_field "$S" N1 sweeps_seen)" "pending/1"
check "pid alive: digested on the first sweep, with --pid" "$(grep -c "\[--pid\]\[$LP\]" "$DIGEST_LOG")" "1"
run_sweep "$S"
check "pid alive: still pending after the second sweep with sweeps_seen=2" "$(rec_where "$S" N1)/$(rec_field "$S" N1 sweeps_seen)" "pending/2"
run_sweep "$S"
check "pid alive: the third sweep moves it to done/ kept-alive" "$(rec_where "$S" N1)/$(rec_field "$S" N1 reap)/$(rec_field "$S" N1 prune)" "done/kept-alive/kept-alive"
check "pid alive: the digest stub logged exactly one call" "$(lines "$DIGEST_LOG")" "1"
kill "$LP" 2>/dev/null

echo "ROW: pid lookup fails"
reset_logs
S="$W/state-nops"; DD="$W/docs-nops"; mkdir -p "$W/nops"
printf '#!/bin/sh\nexit 1\n' > "$W/nops/ps"; chmod +x "$W/nops/ps"
sleep 300 & LP=$!; PIDS="$PIDS $LP"; ps=$(proc_start_of "$LP")
mk_doc "$DD/ACME-9-N1-sweep-2026-11-10.md" ""; mk_rec "$S" 1 "$DD/ACME-9-N1-sweep-2026-11-10.md" "" "" "$LP" "$ps"
PATH="$W/nops:$PATH" PROC_QUERY_PORTABLE=1 run_sweep "$S"
check "pid lookup fails: a live pid is not counted gone" "$(rec_where "$S" N1)/$(rec_field "$S" N1 sweeps_seen)" "pending/1"
kill "$LP" 2>/dev/null

echo "ROW: pid lookup fails and kill -0 is not permitted"
reset_logs
S="$W/state-eperm"; DD="$W/docs-eperm"
sleep 300 & LP=$!; PIDS="$PIDS $LP"; ps=$(proc_start_of "$LP")
mk_doc "$DD/ACME-9-N1-sweep-2026-11-10.md" ""; mk_rec "$S" 1 "$DD/ACME-9-N1-sweep-2026-11-10.md" "" "" "$LP" "$ps"
(
    # shellcheck disable=SC2329
    kill() { if [ "$1" = -0 ] && [ "$2" = "$EPERM_PID" ]; then echo "kill: ($2) - Operation not permitted" >&2; return 1; fi; command kill "$@"; }
    export -f kill; export EPERM_PID="$LP"
    PATH="$W/nops:$PATH" PROC_QUERY_PORTABLE=1 run_sweep "$S"
)
check "pid lookup fails, EPERM: a live pid is not counted gone" "$(rec_where "$S" N1)/$(rec_field "$S" N1 sweeps_seen)" "pending/1"
kill "$LP" 2>/dev/null

echo "ROW: pid lookup fails and kill -0 succeeds while printing No such process"
reset_logs
S="$W/state-killok"; DD="$W/docs-killok"
sleep 300 & LP=$!; PIDS="$PIDS $LP"; ps=$(proc_start_of "$LP")
mk_doc "$DD/ACME-9-N1-sweep-2026-11-10.md" ""; mk_rec "$S" 1 "$DD/ACME-9-N1-sweep-2026-11-10.md" "" "" "$LP" "$ps"
(
    # shellcheck disable=SC2329
    kill() { if [ "$1" = -0 ] && [ "$2" = "$ALIVE_PID" ]; then echo "kill: ($2) - No such process" >&2; return 0; fi; command kill "$@"; }
    export -f kill; export ALIVE_PID="$LP"
    PATH="$W/nops:$PATH" PROC_QUERY_PORTABLE=1 run_sweep "$S"
)
check "pid lookup fails, kill -0 succeeds: a live pid is not counted gone" "$(rec_where "$S" N1)/$(rec_field "$S" N1 sweeps_seen)" "pending/1"
kill "$LP" 2>/dev/null

echo "ROW: pid lookup fails and the pid is absent"
reset_logs
S="$W/state-esrch"; DD="$W/docs-esrch"
sleep 0 & LP=$!; wait "$LP"
mk_doc "$DD/ACME-9-N1-sweep-2026-11-10.md" ""; mk_rec "$S" 1 "$DD/ACME-9-N1-sweep-2026-11-10.md" "" "" "$LP" "1"
PATH="$W/nops:$PATH" PROC_QUERY_PORTABLE=1 run_sweep "$S"
check "pid lookup fails, absent pid: counted gone" "$(rec_where "$S" N1)" "done"

echo "ROW: reused pid"
reset_logs
build_world n 1 0
sleep 300 & LP=$!; PIDS="$PIDS $LP"
rm -rf "$S"; mk_rec "$S" 1 "$DD/ACME-9-N1-sweep-2026-11-10.md" "$R/.claude/worktrees/wm1" "$R" "$LP" "1"
run_sweep "$S"
check "reused pid: counted gone, the digest got --pid \"\"" "$(grep -c '\[--pid\]\[\]\[--projects\]' "$DIGEST_LOG")" "1"
check "reused pid: reaped (dry run, then apply)" "$(lines "$REAP_LOG")" "2"
absent "reused pid: pruned as a gone pid" "$R/.claude/worktrees/wm1"
kill "$LP" 2>/dev/null

echo "ROW: 10-minute bound"
reset_logs
S="$W/state-600"; DD="$W/docs-600"
sleep 300 & LP=$!; PIDS="$PIDS $LP"; ps=$(proc_start_of "$LP")
mk_doc "$DD/ACME-9-N1-sweep-2026-11-10.md" ""; mk_rec "$S" 1 "$DD/ACME-9-N1-sweep-2026-11-10.md" "" "" "$LP" "$ps" "$(( $(now) - 601 ))"
CLOSE_SWEEP_PID_WAIT=60 run_sweep "$S"
check "10-minute bound: leaves pending/ on its first sweep, kept-alive" "$(rec_where "$S" N1)/$(rec_field "$S" N1 prune)" "done/kept-alive"
kill "$LP" 2>/dev/null

echo "ROW: pid gone during the digest"
reset_logs
build_world p 1 0
sleep 2 & LP=$!; PIDS="$PIDS $LP"; ps=$(proc_start_of "$LP")
rm -rf "$S"; mk_rec "$S" 1 "$DD/ACME-9-N1-sweep-2026-11-10.md" "$R/.claude/worktrees/wm1" "$R" "$LP" "$ps"
export DIGEST_SLEEP=3
CLOSE_SWEEP_PID_WAIT=1 run_sweep "$S"
unset DIGEST_SLEEP
check "pid gone during the digest: the digest was passed --pid" "$(grep -c "\[--pid\]\[$LP\]" "$DIGEST_LOG")" "1"
check "pid gone during the digest: reaped in that sweep" "$(lines "$REAP_LOG")" "2"
absent "pid gone during the digest: pruned in that sweep" "$R/.claude/worktrees/wm1"
check "pid gone during the digest: done/ pruned" "$(rec_where "$S" N1)/$(rec_field "$S" N1 prune)" "done/pruned"

echo "ROW: pid wait is a deadline"
reset_logs
S="$W/state-dl"; DD="$W/docs-dl"; t=$(now)
for k in 1 2 3 4 5; do
    sleep 60 & LP=$!; PIDS="$PIDS $LP"; ps=$(proc_start_of "$LP")
    mk_doc "$DD/ACME-9-N$k-sweep-2026-11-10.md" ""
    mk_rec "$S" "$k" "$DD/ACME-9-N$k-sweep-2026-11-10.md" "" "" "$LP" "$ps" "$((t + 2 * (k - 1)))"
done
t0=$(now); CLOSE_SWEEP_PID_WAIT=4 run_sweep "$S"; t1=$(now)
el=$((t1 - t0))
check "pid wait is a deadline: about 12 s in total (newest closed_at plus 4 s), not 20 s" "$([ "$el" -ge 11 ] && [ "$el" -le 16 ] && echo ok || echo "elapsed=$el")" "ok"
check "pid wait is a deadline: all five were digested once" "$(lines "$DIGEST_LOG")" "5"
for p in $PIDS; do kill "$p" 2>/dev/null; done; PIDS=""

echo "ROW: drain race (the pause seam)"
reset_logs
S="$W/state-race"; DD="$W/docs-race"
sleep 300 & LP=$!; PIDS="$PIDS $LP"; ps=$(proc_start_of "$LP")
mk_doc "$DD/ACME-9-N1-sweep-2026-11-10.md" ""; mk_rec "$S" 1 "$DD/ACME-9-N1-sweep-2026-11-10.md" "" "" "$LP" "$ps"
mkdir -p "$S/run.$GONE_PID" "$S/run.$$"
PAUSE="$W/pause"; : > "$PAUSE"
sweep_guard "$S" || exit 1
CLOSE_SWEEP_STATE_DIR="$S" CLOSE_SWEEP_TEST_PAUSE_FILE="$PAUSE" bash "$SWEEP" --drain > "$W/sweep.out" 2>&1 & DR=$!
i=0; while [ ! -e "$PAUSE.blocked" ] && [ "$i" -lt 40 ]; do sleep 0.5; i=$((i + 1)); done
check "drain race: the drain blocks on the pause file between its last scan and its release" "$([ -e "$PAUSE.blocked" ] && echo blocked)" "blocked"
mk_doc "$DD/ACME-9-N2-sweep-2026-11-10.md" ""; mk_rec "$S" 2 "$DD/ACME-9-N2-sweep-2026-11-10.md" "" "" "$GONE_PID" "" "$(( $(now) + 1 ))"
rm -f "$PAUSE"
i=0; while kill -0 "$DR" 2>/dev/null && [ "$i" -lt 60 ]; do sleep 0.5; i=$((i + 1)); done
check "drain race: the new record was processed before the holder exited" "$(rec_where "$S" N2)" "done"
check "drain race: a record already seen in the run is not re-taken" "$(grep -c "\[$(rec_field "$S" N1 sid)\]" "$DIGEST_LOG")" "1"
check "drain race: the seen record stays pending" "$(rec_where "$S" N1)" "pending"
absent "drain race: a dead owner's run directory is removed" "$S/run.$GONE_PID"
exists "drain race: a live owner's run directory is left alone" "$S/run.$$"
rm -rf "$S/run.$$"
kill "$LP" 2>/dev/null

echo "ROW: pid exits at 25 s (the real digest step, a 60 s wait)"
reset_logs
build_world q 1 0
unset WORKER_SESSION_DIGEST_STEP_BIN
export WORKER_SESSION_DIGEST_BIN="$W/stubs/digestbin.sh" WORKER_SESSION_DIGEST_STATE_DIR="$W/dg-state" \
    HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$W/dg-fail.jsonl" HIMMEL_EVAL_RUNS_LEDGER="$W/dg-eval.jsonl"
export WORKER_SESSION_DIGEST_SETTLE_MAX=15 WORKER_SESSION_DIGEST_SETTLE_QUIET=3
SID25=4670c3a0-2222-4000-8000-000000000001
printf '{"type":"x","cwd":"/x","sessionId":"%s"}\n' "$SID25" > "$PROJECTS/-x/$SID25.jsonl"
printf '#!/usr/bin/env bash\nprintf '"'"'{"digest_v":1,"mapper_v":1,"trajectory_v":null,"session":"%s","status":"ok","model":null,"metrics":{},"failures":[]}\\n'"'"'\n' "$SID25" > "$W/stubs/digestbin.sh"
chmod +x "$W/stubs/digestbin.sh"
sleep 25 & LP=$!; PIDS="$PIDS $LP"; ps=$(proc_start_of "$LP")
rm -rf "$S"; mk_rec "$S" 1 "$DD/ACME-9-N1-sweep-2026-11-10.md" "$R/.claude/worktrees/wm1" "$R" "$LP" "$ps" "$(now)" "$SID25"
CLOSE_SWEEP_PID_WAIT=60 run_sweep "$S"
check "pid exits at 25 s: one drain ends with the record in done/" "$(rec_where "$S" N1)" "done"
contains "pid exits at 25 s: digest=ok" "$(rec_field "$S" N1 digest)" "digest=ok"
check "pid exits at 25 s: the reap applied" "$(lines "$REAP_LOG")" "2"
check "pid exits at 25 s: prune=pruned" "$(rec_field "$S" N1 prune)" "pruned"
export WORKER_SESSION_DIGEST_STEP_BIN="$W/stubs/digest.sh"
unset WORKER_SESSION_DIGEST_BIN WORKER_SESSION_DIGEST_SETTLE_MAX WORKER_SESSION_DIGEST_SETTLE_QUIET

echo "ROW: a worktree removed by hand after a failed close loses its plugin rows at the next drain"
reset_logs
export CLEAN_SH_BIN="$W/stubs/clean-fail.sh"
build_world hand 2 0
export HIMMEL_INSTALLED_PLUGINS_JSON="$W/installed_plugins-hand.json"
HW="$R/.claude/worktrees/wm1"; KW="$R/.claude/worktrees/wm2"
jq -n --arg a "$HW" --arg b "$KW" --arg live "$R" \
    '{version:2,plugins:{"p@himmel":[{scope:"user",installPath:"/x"},{scope:"project",projectPath:$a},{scope:"local",projectPath:$a},{scope:"project",projectPath:$b},{scope:"project",projectPath:$live}]}}' \
    > "$HIMMEL_INSTALLED_PLUGINS_JSON"
run_sweep "$S"
check "hand removal: both records failed while the folders existed" "$(njson "$S/failed")/$(njson "$S/pending")" "2/0"
check "hand removal: before the removal the rows of the failed worktree stay" "$(jq -r --arg a "$HW" '[.plugins[][] | select(.projectPath == $a)] | length' "$HIMMEL_INSTALLED_PLUGINS_JSON")" "2"
rm -rf "$HW"
run_sweep "$S"
check "hand removal: the next drain, with nothing pending, drops the removed folder's rows" "$(jq -r --arg a "$HW" '[.plugins[][] | select(.projectPath == $a)] | length' "$HIMMEL_INSTALLED_PLUGINS_JSON")" "0"
check "hand removal: the row of a folder still on disk stays" "$(jq -r --arg b "$KW" '[.plugins[][] | select(.projectPath == $b)] | length' "$HIMMEL_INSTALLED_PLUGINS_JSON")" "1"
check "hand removal: the user row and the live path's row stay" "$(jq -r --arg live "$R" '[.plugins[][] | select(.scope == "user" or .projectPath == $live)] | length' "$HIMMEL_INSTALLED_PLUGINS_JSON")" "2"
unset HIMMEL_INSTALLED_PLUGINS_JSON
reset_logs

echo "ROW: a failing gone-path prune warns and the drain still finishes"
reset_logs
printf '#!/usr/bin/env bash\nexit 1\n' > "$W/stubs/prune-fail.sh"
S="$W/state-prunefail"; mkdir -p "$S"
rc=0; DEDUPE_PLUGIN_INSTALLS_BIN="$W/stubs/prune-fail.sh" run_sweep "$S" || rc=$?
check "failing prune: the drain returns 0" "$rc" "0"
contains "failing prune: the warning is logged" "$(sweep_out)" "WARN the gone-path plugin prune failed"
exists "failing prune: the last-drain marker is still written" "$S/last"
reset_logs

echo "ROW: 11433a2 a residue record on a big PR list is pruned, with a checkpoint"
reset_logs
R="$W/repo-big"; S="$W/state-big"; DD="$W/docs-big"; mk_repo "$R" owner/repo
wt=$(mk_wt "$R" wbig fix/big-closed); tip=$(wt_commit "$wt" big.txt "closed PR work"); push_ref "$R" fix/big-closed "$tip"
list_row owner/repo owner/repo fix/big-closed closed "$tip"
i=0; while [ "$i" -lt 3000 ]; do list_row owner/repo owner/repo "other/b$i" merged "$tip"; i=$((i + 1)); done
mkdir -p "$wt/.claude/logs"; echo x > "$wt/.claude/logs/x"
mk_doc "$DD/ACME-9-N1-big-2026-11-10.md" "$wt"; mk_rec "$S" 1 "$DD/ACME-9-N1-big-2026-11-10.md" "$wt" "$R"
rc=0; run_sweep "$S" || rc=$?
check "11433a2: the drain returns 0" "$rc" "0"
check "11433a2: prune=pruned on a PR list over 64 KB" "$(rec_field "$S" N1 prune)" "pruned"
absent "11433a2: the tree is gone" "$wt"
check "11433a2: the -reclaim checkpoint parents the tip" "$(g "$R" rev-parse --verify -q "refs/checkpoints/wbig-reclaim^1" 2>/dev/null)" "$tip"
reset_logs

echo "ROW: 11433b3 a T3 tree named by a residue record is kept, never failed"
reset_logs
R="$W/repo-t3"; S="$W/state-t3"; DD="$W/docs-t3"; mk_repo "$R" owner/repo
T3WT="$HOME/.t3/worktrees/proj/t3x"; mkdir -p "$HOME/.t3/worktrees/proj"
g "$R" worktree add -q "$T3WT" -b fix/t3x "$BASE" >/dev/null 2>&1
tip=$(wt_commit "$T3WT" t3.txt "t3 work"); push_ref "$R" fix/t3x "$tip"
list_row owner/repo owner/repo fix/t3x closed "$tip"
mk_doc "$DD/ACME-9-N1-t3-2026-11-10.md" "$T3WT"; mk_rec "$S" 1 "$DD/ACME-9-N1-t3-2026-11-10.md" "$T3WT" "$R"
rc=0; run_sweep "$S" || rc=$?
check "11433b3: the drain returns 0" "$rc" "0"
check "11433b3: prune=kept" "$(rec_field "$S" N1 prune)" "kept"
exists "11433b3: the T3 tree is still there" "$T3WT"
reset_logs

tree_lock() {
    local p
    p=$(cd "$1" && pwd -P) || return 1
    printf '%s-%s.lock' "$(basename "$p" | sed -E 's/[^A-Za-z0-9._-]/-/g')" "$(printf '%s' "$p" | cksum | tr ' ' '-')"
}

echo "ROW: 11433q2 a tree another prune holds past the wait is kept, never failed"
reset_logs
R="$W/repo-busy"; S="$W/state-busy"; DD="$W/docs-busy"; mk_repo "$R" owner/repo
wt=$(mk_wt "$R" wbusy fix/busy); tip=$(wt_commit "$wt" busy.txt "closed PR work"); push_ref "$R" fix/busy "$tip"
list_row owner/repo owner/repo fix/busy closed "$tip"
mk_doc "$DD/ACME-9-N1-busy-2026-11-10.md" "$wt"; mk_rec "$S" 1 "$DD/ACME-9-N1-busy-2026-11-10.md" "$wt" "$R"
mkdir -p "$R/.git/himmel-worktree-prune.d"
rm -f "$W/held-busy"
himmel_flock "$R/.git/himmel-worktree-prune.d/$(tree_lock "$wt")" bash -c ": > \"\$1\"; exec sleep 90" _ "$W/held-busy" & HOLDER=$!; PIDS="$PIDS $HOLDER"
i=0; while [ ! -e "$W/held-busy" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
exists "11433q2: the other holder took the tree lock" "$W/held-busy"
rc=0; CLOSE_SWEEP_PRUNE_RETRIES=0 T3CODE_HOME="$W/no-such-t3" run_sweep "$S" || rc=$?
check "11433q2: the drain returns 0" "$rc" "0"
check "11433q2: prune=kept" "$(rec_field "$S" N1 prune)" "kept"
exists "11433q2: the tree is still there" "$wt"
pkill -P "$HOLDER" 2>/dev/null; kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null
reset_logs

echo "ROW: 11433q4 a tree another prune removed during the wait ends gone"
reset_logs
R="$W/repo-gone"; S="$W/state-gone"; DD="$W/docs-gone"; mk_repo "$R" owner/repo
wt=$(mk_wt "$R" wgone fix/gone); tip=$(wt_commit "$wt" gone.txt "closed PR work"); push_ref "$R" fix/gone "$tip"
list_row owner/repo owner/repo fix/gone closed "$tip"
mk_doc "$DD/ACME-9-N1-gone-2026-11-10.md" "$wt"; mk_rec "$S" 1 "$DD/ACME-9-N1-gone-2026-11-10.md" "$wt" "$R"
mkdir -p "$R/.git/himmel-worktree-prune.d" "$W/fl-bin"
REAL_FLOCK=$(type -P flock || printf '%s' "$ROOT/scripts/lib/flock-fallback/flock")
cat > "$W/fl-bin/flock" <<STUB
#!/usr/bin/env bash
[ "\$*" != "-w 30 6" ] || : > "$W/waiting"
exec "$REAL_FLOCK" "\$@"
STUB
chmod +x "$W/fl-bin/flock"
rm -f "$W/waiting" "$W/held"
cat > "$W/fl-bin/holder.sh" <<STUB
: > "$W/held"
i=0
while [ ! -e "$W/waiting" ] && [ "\$i" -lt 600 ]; do sleep 0.1; i=\$((i + 1)); done
"$REAL_GIT" -C "$R" worktree remove "$wt"
STUB
himmel_flock "$R/.git/himmel-worktree-prune.d/$(tree_lock "$wt")" bash "$W/fl-bin/holder.sh" & HOLDER=$!; PIDS="$PIDS $HOLDER"
i=0; while [ ! -e "$W/held" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
rc=0; CLOSE_SWEEP_PRUNE_RETRIES=0 T3CODE_HOME="$W/no-such-t3" PATH="$W/fl-bin:$PATH" run_sweep "$S" || rc=$?
wait "$HOLDER" 2>/dev/null
exists "11433q4: the drain's prune waited on the tree lock" "$W/waiting"
check "11433q4: the drain returns 0" "$rc" "0"
check "11433q4: prune=gone" "$(rec_field "$S" N1 prune)" "gone"
absent "11433q4: the tree is gone" "$wt"
check "11433q4: the branch is kept" "$(g "$R" rev-parse --verify -q refs/heads/fix/gone)" "$tip"
lacks "11433q4: no partway failure is printed" "$(sweep_out)" "FAILED PARTWAY"
reset_logs

echo "ROW: 13521 the sweep removes no tree a T3 thread owns or that holds ignored user files"
reset_logs
R="$W/repo-own"; S="$W/state-own"; DD="$W/docs-own"; mk_repo "$R" owner/repo
printf 'secret-notes/\nnode_modules/\n__pycache__/\ndist/\n' >> "$R/.git/info/exclude"
mkdir -p "$HOME/.t3/worktrees/proj"
merged_rec() {
    local k="$1" wt="$2" tip
    g "$R" worktree add -q "$wt" -b "own$k" "$BASE" >/dev/null 2>&1
    tip=$(wt_commit "$wt" "own$k.txt" "own $k")
    squash_main "$R" "own$k" "feat: own $k (#$((600 + k)))"
    list_row owner/repo owner/repo "own$k" merged "$tip"
    mk_doc "$DD/ACME-9-N$k-own-2026-11-10.md" "$wt" "$((600 + k))" "$tip"
    mk_rec "$S" "$k" "$DD/ACME-9-N$k-own-2026-11-10.md" "$wt" "$R"
}
C="$R/.claude/worktrees"
merged_rec 1 "$C/notes"; mkdir -p "$C/notes/secret-notes"; echo n > "$C/notes/secret-notes/n.txt"
merged_rec 2 "$C/built"
for d in node_modules/p __pycache__ .claude/logs; do mkdir -p "$C/built/$d"; echo n > "$C/built/$d/f"; done
merged_rec 3 "$C/idle"
merged_rec 4 "$HOME/.t3/worktrees/proj/idle2"
merged_rec 5 "$C/settled"
merged_rec 6 "$C/archived"
merged_rec 7 "$C/free"
merged_rec 8 "$C/dist"; mkdir -p "$C/dist/dist"; echo n > "$C/dist/dist/f"
ln -s "$C/idle" "$W/idle-link"
mkdir -p "$W/t3ud"
python3 -I - "$W/t3ud/statev2.sqlite" "$W/idle-link" "$HOME/.t3/worktrees/proj/idle2" "$C/settled" "$C/archived" <<'PY'
import json, sqlite3, sys
db, idle, idle2, settled, archived = sys.argv[1:]
con = sqlite3.connect(db)
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
for tid, arch, path, extra in (("t-idle", None, idle, {"settledOverride": "active"}), ("t-idle2", None, idle2, {}),
                               ("t-settled", None, settled, {"settledOverride": "settled"}), ("t-archived", "x", archived, {})):
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,NULL,?)", (tid, arch, json.dumps(dict(extra, worktreePath=path))))
con.commit()
PY
export T3_USERDATA="$W/t3ud"
rc=0; run_sweep "$S" || rc=$?
check "13521: the drain returns 0" "$rc" "0"
exists "13521: ignored notes stay" "$C/notes/secret-notes/n.txt"
check "13521: the record names the first file" "$(rec_where "$S" N1)/$(rec_field "$S" N1 prune)" "done/kept:ignored files that may be user data, first: secret-notes/"
contains "13521: the log names the worktree and the file" "$(sweep_out)" "kept $C/notes: ignored files that may be user data, first: secret-notes/"
absent "13521: ignored files on the harmless list only: removed" "$C/built"
exists "13521: an idle thread's tree under .claude/worktrees stays" "$C/idle"
check "13521: the record names the thread, matched through a symlink" "$(rec_field "$S" N3 prune)" "kept:owned by T3 thread t-idle"
[ "$(uname -s)" = Darwin ] || exists "13521: an idle thread's tree under .t3/worktrees stays" "$HOME/.t3/worktrees/proj/idle2"
[ "$(uname -s)" = Darwin ] || check "13521: the record names that thread" "$(rec_field "$S" N4 prune)" "kept:owned by T3 thread t-idle2"
absent "13521: a settled thread owns nothing" "$C/settled"
absent "13521: an archived thread owns nothing" "$C/archived"
absent "13521: a finished clean tree without a thread is removed" "$C/free"
exists "13521: a built dist folder keeps the tree (known cost)" "$C/dist"
check "13521: the record of a built tree names the folder" "$(rec_where "$S" N8)/$(rec_field "$S" N8 prune)" "done/kept:ignored files that may be user data, first: dist/"
check "13521: kept records are done, none failed or pending" "$(njson "$S/done")/$(njson "$S/failed")/$(njson "$S/pending")" "8/0/0"

echo "ROW: 13521 a question T3 cannot answer keeps; no T3 removes"
reset_logs
R="$W/repo-t3u"; S="$W/state-t3u"; DD="$W/docs-t3u"; mk_repo "$R" owner/repo; C="$R/.claude/worktrees"
merged_rec 1 "$C/unread"
mkdir -p "$W/t3bad"; echo "not a database" > "$W/t3bad/statev2.sqlite"
T3_USERDATA="$W/t3bad" run_sweep "$S"
exists "13521: T3 not readable keeps" "$C/unread"
check "13521: T3 not readable is said" "$(rec_where "$S" N1)/$(rec_field "$S" N1 prune)" "done/kept:the T3 threads cannot be read"
merged_rec 2 "$C/nofolder"
mkdir -p "$W/t3nofolder"
python3 -I - "$W/t3nofolder/statev2.sqlite" "$C/nofolder" <<'PY' || bad "13521: setup: the made-up table with another folder key"
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t-moved',NULL,NULL,?)", (json.dumps({"workspacePath": sys.argv[2]}),))
con.commit()
PY
T3_USERDATA="$W/t3nofolder" run_sweep "$S"
exists "13521: threads that name no folder keep" "$C/nofolder"
check "13521: and it is said" "$(rec_field "$S" N2 prune)" "kept:the T3 threads cannot be read"
unset T3_USERDATA
merged_rec 3 "$C/notable"
mkdir -p "$W/t3notable"
T3CODE_HOME="$W/t3notable" run_sweep "$S"
exists "13521: a T3 home without a table keeps" "$C/notable"
check "13521: and that is said" "$(rec_field "$S" N3 prune)" "kept:the T3 threads cannot be read"
merged_rec 5 "$C/emptyfield"
mkdir -p "$W/t3empty"
python3 -I - "$W/t3empty/statev2.sqlite" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
for tid, body in (("t-null", {"worktreePath": None}), ("t-blank", {"worktreePath": ""})):
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,NULL,NULL,?)", (tid, json.dumps(body)))
con.commit()
PY
T3_USERDATA="$W/t3empty" run_sweep "$S"
absent "13521: threads whose folder field is empty hold nothing" "$C/emptyfield"
merged_rec 4 "$C/not3"
T3CODE_HOME="$W/no-such-t3" run_sweep "$S"
absent "13521: a machine without T3 removes as before" "$C/not3"
t3_records() {
    python3 -I - "$@" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
for n, body in enumerate(sys.argv[2:]):
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,NULL,NULL,?)", ("t-r%d" % n, json.dumps(json.loads(body))))
con.commit()
PY
}
merged_rec 6 "$C/onenokey"
mkdir -p "$W/t3onenokey"
t3_records "$W/t3onenokey/statev2.sqlite" '{"worktreePath": null}' '{}' || bad "13521: setup: the table with one record without the key"
T3_USERDATA="$W/t3onenokey" run_sweep "$S"
exists "13521: one open record without the folder key keeps" "$C/onenokey"
check "13521: and it is said for that record" "$(rec_field "$S" N6 prune)" "kept:the T3 threads cannot be read"
merged_rec 7 "$C/otherfield"
mkdir -p "$W/t3other"
t3_records "$W/t3other/statev2.sqlite" "{\"worktreePath\": null, \"checkout\": {\"paths\": [\"$C/otherfield\"]}}" || bad "13521: setup: the table naming the folder elsewhere"
T3_USERDATA="$W/t3other" run_sweep "$S"
exists "13521: a folder named in another field keeps" "$C/otherfield"
check "13521: and that owner is named" "$(rec_field "$S" N7 prune)" "kept:owned by T3 thread t-r0"
merged_rec 8 "$C/unheld"
mkdir -p "$W/t3unheld"
t3_records "$W/t3unheld/statev2.sqlite" '{"settledOverride": "settled"}' "{\"worktreePath\": \"$R\"}" || bad "13521: setup: the table that holds nothing"
T3_USERDATA="$W/t3unheld" run_sweep "$S"
absent "13521: a settled record without the key and a thread in the main checkout hold nothing" "$C/unheld"
merged_rec 9 "$C/snoozed"
mkdir -p "$W/t3snoozed"
t3_records "$W/t3snoozed/statev2.sqlite" "{\"worktreePath\": \"$C/snoozed\", \"snoozedUntil\": \"2999-01-01T00:00:00Z\"}" || bad "13521: setup: the table with a snoozed thread"
T3_USERDATA="$W/t3snoozed" run_sweep "$S"
exists "13521: a snoozed open thread keeps its tree" "$C/snoozed"
check "13521: and the snoozed thread is named" "$(rec_field "$S" N9 prune)" "kept:owned by T3 thread t-r0"
merged_rec 10 "$C/twin"
mkdir -p "$W/t3twin" "$C/twin-2"
t3_records "$W/t3twin/statev2.sqlite" "{\"worktreePath\": \"$C/twin-2\"}" || bad "13521: setup: the table with a thread on the neighbour"
T3_USERDATA="$W/t3twin" run_sweep "$S"
absent "13521: a thread on <path>-2 does not keep <path>" "$C/twin"
reset_logs

echo
echo "test-close-sweep: $pass passed, $fails failed"
[ "$fails" -eq 0 ]
