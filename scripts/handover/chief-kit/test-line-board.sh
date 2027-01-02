#!/usr/bin/env bash
# Promise: line-board.sh says MERGE only for a head with a GO file of go.sh at that head whose checks pass again, a source that is missing is named, and a run changes no file.
set -uo pipefail
CLAIM=0
[ "${1:-}" != --claim ] || CLAIM=1
if [ "$(uname -s)" != Linux ]; then
    echo "SKIP - the state database behind the line board needs Linux"
    exit 0
fi
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="$(cd "$HERE/../.." && pwd)"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_JUDGE_NOVERDICT HIMMEL_BUCKET_DIR GH_CMD GIT_DIR GIT_WORK_TREE HIMMELCTL_CACHE_DIR HIMMEL_STATE_NOW 2>/dev/null || true

T="$(mktemp -d -t line-board-test.XXXXXX)" || { echo "FAIL: mktemp" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
T="$(cd "$T" && pwd -P)"
LOG="$T.calls"
trap 'rm -rf "$T" "$LOG"' EXIT
mkdir -p "$T/tmp" "$T/bin" "$T/root/.locks/go" "$T/himmel/scripts/handover/chief-kit"
mkdir -m 700 "$T/scratch" "$T/scratch/home" "$T/scratch/db"
export TMPDIR="$T/tmp" HOME="$T/scratch/home" HANDOVER_DIR="$T/root" USER_SLUG=u
export HIMMEL_TMP_ROOT="$T/scratch" HIMMEL_STATE_DB_DIR="$T/scratch/db"
R="$T/himmel" V="$T/root/u/himmel/verdicts" BOARD="$T/himmel/scripts/handover/chief-kit/line-board.sh"
mkdir -p "$V" "$T/root/u/himmel/judge-pending" "$HOME/.config/himmel" "$HOME/.himmel/state/cp"
printf '%064d\n' 7 > "$HOME/.config/himmel/go-hmac.key"

fails=0
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1"; fails=$((fails + 1)); }
same() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got [$2], want [$3]"; fi; }

cp -R "$SCRIPTS/lib" "$SCRIPTS/state" "$R/scripts/"
cp "$HERE/line-board.sh" "$BOARD" || { echo "FAIL: scripts/handover/chief-kit/line-board.sh does not exist"; exit 1; }
cat > "$R/scripts/lib/gh-read.sh" <<'STUB'
#!/usr/bin/env bash
echo "gh $1 $2" >> "$CALLS"
[ -z "${STUB_GH_FAIL:-}" ] && cat "$STUB_GH_JSON"
STUB
cat > "$R/scripts/handover/chief-kit/ready-check.sh" <<'STUB'
#!/usr/bin/env bash
echo "ready-check $*" >> "$CALLS"
mkdir -p "$GH_PR_SNAPSHOT_CACHE_DIR" && echo x > "$GH_PR_SNAPSHOT_CACHE_DIR/1.json"
echo x >> "$READY_CHECK_FAIL_LEDGER"
printf '%b\n' "$STUB_READY_TEXT"
exit "$STUB_READY_RC"
STUB
cat > "$R/scripts/handover/chief-kit/cr-disposition.sh" <<'STUB'
#!/usr/bin/env bash
echo "findings $*" >> "$CALLS"
echo "finding f1 has no disposition"
exit "${STUB_FINDINGS_RC:-0}"
STUB
cat > "$R/scripts/handover/chief-kit/chain-plan-core.sh" <<'STUB'
#!/usr/bin/env bash
echo "predecessor $*" >> "$CALLS"
[ -z "${STUB_PRED:-}" ] || { echo "REFUSE-PAIR PROJ-1 PROJ-99 $STUB_PRED"; exit 1; }
STUB
cat > "$T/bin/date" <<'STUB'
#!/bin/sh
if [ "$*" = '+%Y-%m-%d %H:%M' ]; then
    if grep -q '^gh ' "$CALLS" 2>/dev/null; then echo AFTER-THE-READ; else echo BEFORE-THE-READ; fi
    exit 0
fi
PATH="${PATH#*:}" exec date "$@"
STUB
chmod 755 "$T/bin/date"
export CALLS="$LOG" STUB_GH_JSON="$T/gh.json"
: > "$LOG"

g() { git -C "$R" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
g init -q -b main
g remote add origin https://github.com/acme/himmel.git
g commit -q --allow-empty -m init
g update-ref refs/remotes/origin/main HEAD
TREE="$(g rev-parse 'HEAD^{tree}')" BASE="$(g rev-parse HEAD)"
OLD="" HEAD_=""
two_commits() {
    OLD="$(g commit-tree "$TREE" -p "$BASE" -m "$1 old")"
    HEAD_="$(g commit-tree "$TREE" -p "$OLD" -m "$1 new")"
    g update-ref "refs/heads/$1" "$HEAD_"
}

# shellcheck source=scripts/lib/go-gate.sh
. "$SCRIPTS/lib/go-gate.sh"
ago() { jq -rn --argjson m "$1" 'now - $m * 60 | strftime("%Y-%m-%dT%H:%M:%SZ")'; }
verdict() {
    local qid="$1" word="$2" head="$3" pr="$4" branch="$5" age="${6:-30}" sign="${7:-yes}" f mac
    f="$V/$qid/judge.md"
    mkdir -p "$V/$qid"
    {
        # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
        printf '# VERDICT %s - judge\n\nwritten-at: %s\n\n## Verdict\n\n**%s** for head `%s`.\n\n' "$qid" "$(ago "$age")" "$word" "$head"
        [ "$pr" = - ] || printf 'pr: %s\n' "$pr"
        printf 'branch: %s\nmodel: claude-opus-5-6\neffort: high\n' "$branch"
        [ -z "${EXTRA:-}" ] || printf '%s\n' "$EXTRA"
        printf '\nnote: x\n'
    } > "$f"
    mac="$(go_verdict_mac u/himmel "$qid" judge < "$f")"
    [ "$sign" = yes ] || mac="$(printf '%064d' 1)"
    printf 'mac: %s\n' "$mac" >> "$f"
}
supersedes() { printf 'supersedes: %s/judge:%s' "$1" "$(go_record_sha256 < "$V/$1/judge.md")"; }
launch() {
    local f="$HOME/.claude/himmel/launch-logs/$1.log" at; at="$(ago "$4")"
    mkdir -p "${f%/*}"
    printf 'headed-arm-worker: profile=console-judge lane=claude-t3 model=claude-opus-5-6 role=judge session=%s session_id=t3:x launched=%s route_id=0123456789ab asked_effort=high provider=p head=%s branch=%s\n' "$1" "$at" "$2" "$3" > "$f"
}
go_file() {
    printf 'head=%s\ntrust-reviewed=%s\ncontract=yes\nmac=%s\n' "$2" "${4:-}" "$3" > "$T/root/.locks/go/$1.$2"
}

GH="[]" PRS="[]"
pr() {
    local n="$1" branch="$2" merge="$3" checks="$4" live
    two_commits "$branch"
    live="${5:-$HEAD_}"
    PRS=$(jq -c --argjson n "$n" --arg b "$branch" --arg h "$HEAD_" '. + [{n: $n, b: $b, h: $h}]' <<< "$PRS")
    [ "$merge" != unlisted ] || return 0
    GH=$(jq -c --argjson n "$n" --arg h "$live" --arg m "$merge" --argjson c "$checks" --argjson d "${6:-false}" --arg b "$branch" --arg t "fix: [PROJ-$((n - 100))] x" \
        '. + [{number: $n, headRefOid: $h, headRefName: $b, title: $t, isDraft: $d, mergeStateStatus: $m, statusCheckRollup: $c, url: "https://github.com/acme/himmel/pull/\($n)"}]' <<< "$GH")
}
GREEN='[{"name":"unit","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-01-01T00:00:00Z"}]'
RED='[{"name":"unit","workflowName":"ci","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-01-01T00:00:00Z"}]'
RUN='[{"name":"unit","workflowName":"ci","status":"IN_PROGRESS","conclusion":"","startedAt":"2026-01-01T00:00:00Z"}]'
RERUN='[{"name":"unit","workflowName":"ci","status":"COMPLETED","conclusion":"CANCELLED","startedAt":"2026-01-01T00:00:00Z"},{"name":"unit","workflowName":"ci","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-01-01T01:00:00Z"},{"context":"CodeRabbit","state":"PENDING","createdAt":"2026-01-01T00:00:00Z"}]'

approved() { pr "$@"; verdict "j$1" GO "$HEAD_" "$1" "$2"; }
approved 101 fix/proj-1-good CLEAN "$GREEN"
approved 102 fix/proj-2-moved CLEAN "$GREEN" "$(printf 'a%.0s' {1..40})"
approved 103 fix/proj-3-draft CLEAN "$GREEN" "" true
approved 104 fix/proj-4-held CLEAN "$GREEN"
pr 105 fix/proj-5-unsigned CLEAN "$GREEN"; verdict j105 GO "$HEAD_" 105 fix/proj-5-unsigned 30 no
approved 106 fix/proj-6-nogo CLEAN "$GREEN"; verdict j106b NO-GO "$HEAD_" 106 fix/proj-6-nogo 5
approved 107 fix/proj-7-conflict DIRTY "[]"
approved 108 fix/proj-8-red UNSTABLE "$RED"
pr 109 fix/proj-9-asked CLEAN "$GREEN"
printf 'qid: j109\npr: 109\nhead: %s\ndispatched-at: %s\ndispatched-epoch: %s\nspec: s\n' "$HEAD_" "$(ago 20)" "$(($(date +%s) - 1200))" > "$T/root/u/himmel/judge-pending/109.$HEAD_.j109"
pr 110 fix/proj-10-branch-go CLEAN "$GREEN"; verdict j110 GO "$HEAD_" - fix/proj-10-branch-go
pr 111 fix/proj-11-older CLEAN "$GREEN"; verdict j111 GO "$OLD" 111 fix/proj-11-older
pr 112 fix/proj-12-unjudged CLEAN "$GREEN"
approved 113 fix/proj-13-running BLOCKED "$RUN"
approved 114 fix/proj-14-computing UNKNOWN "$GREEN"
approved 115 fix/proj-15-forged-go CLEAN "$GREEN"; go_file 115 "$HEAD_" "$(printf '%064d' 2)"
approved 116 no-ticket-here CLEAN "$GREEN"
approved 117 fix/proj-17-unlisted unlisted "$GREEN"
approved 118 fix/proj-18-stopped CLEAN "$GREEN"; : > "$HOME/.himmel/state/cp/off.pr-118"
approved 119 fix/proj-19-branch-nogo CLEAN "$GREEN"; verdict j119b NO-GO "$HEAD_" - fix/proj-19-branch-nogo
approved 120 fix/proj-1-second-pr UNSTABLE "$RED"
pr 121 fix/proj-21-bad-marker CLEAN "$GREEN"; echo junk > "$T/root/u/himmel/judge-pending/121.$HEAD_.j121"
approved 122 fix/proj-22-go-signed UNSTABLE "$RERUN"; go_file 122 "$HEAD_" "$(go_mac 122 "$HEAD_" acme/himmel "" yes)"
approved 123 fix/proj-23-no-checks CLEAN "[]"
approved 124 fix/proj-24-behind BEHIND "$GREEN"
approved 125 fix/proj-25-red-but-clean CLEAN "$RED"
superseded_nogo() {
    pr "$1" "$2" CLEAN "$GREEN"
    verdict "j$1a" GO "$HEAD_" "$1" "$2" 40
    EXTRA="nogo-cause: $3" verdict "j$1b" NO-GO "$HEAD_" "$1" "$2" 20
    EXTRA="$(supersedes "j$1b")${4:+$'\n'$4}" verdict "j$1c" GO "$HEAD_" "$1" "$2" 10
}
superseded_nogo 126 fix/proj-26-superseded ci
approved 127 fix/proj-27-rebased CLEAN "$GREEN"
verdict j127b NO-GO "$(g commit-tree "$TREE" -p "$BASE" -m "before the rebase")" - fix/proj-27-rebased 60
approved 128 fix/proj-28-later-nogo CLEAN "$GREEN"
verdict j128b NO-GO "$(g commit-tree "$TREE" -p "$HEAD_" -m "after the head")" - fix/proj-28-later-nogo 5
superseded_nogo 129 fix/proj-29-ruled authority "ruling: 7"
mkdir -p "$T/root/u/himmel/specs/decisions"
echo '{"id": 7, "reserved": false, "status": "in-force", "replaces": [], "tickets": ["PROJ-29"]}' > "$T/root/u/himmel/specs/decisions/rulings-in-force.jsonl"
pr 135 fix/proj-45-plain-go CLEAN "$GREEN"; go_file 135 "$HEAD_" "$(go_mac 135 "$HEAD_" acme/himmel "" yes)"
approved 137 fix/proj-46-trust-go CLEAN "$GREEN"; go_file 137 "$HEAD_" "$(go_mac 137 "$HEAD_" acme/himmel j137 yes)" j137
approved 138 fix/proj-47-ci-nogo CLEAN "$GREEN"; EXTRA="nogo-cause: ci" verdict j138b NO-GO "$HEAD_" 138 fix/proj-47-ci-nogo 5
approved 139 fix/proj-48-judged-plain-go CLEAN "$GREEN"; go_file 139 "$HEAD_" "$(go_mac 139 "$HEAD_" acme/himmel "" yes)"
KEEP="$PRS"; approved 130 fix/proj-30-only-github CLEAN "$GREEN"; verdict j130b GO "$HEAD_" - fix/proj-30-only-github; PRS="$KEEP"
pr 131 fix/proj-41-t3-judge CLEAN "$GREEN"; launch j131 "$HEAD_" fix/proj-41-t3-judge 20
approved 132 fix/proj-42-t3-answered CLEAN "$GREEN"; launch j132 "$HEAD_" fix/proj-42-t3-answered 50
pr 133 fix/proj-43-t3-long-ago CLEAN "$GREEN"; launch j133 "$HEAD_" fix/proj-43-t3-long-ago 90
approved 134 fix/proj-44-blocked BLOCKED "$GREEN"
two_commits fix/proj-40-asked; verdict j40 GO "$OLD" - fix/proj-40-asked; launch j40b "$HEAD_" fix/proj-40-asked 15
two_commits fix/proj-31-tip; verdict j31 GO "$HEAD_" - fix/proj-31-tip
two_commits fix/proj-32-nogo; verdict j32 NO-GO "$HEAD_" - fix/proj-32-nogo
two_commits fix/proj-33-older; verdict j33 GO "$OLD" - fix/proj-33-older
two_commits fix/proj-4-held-branch; verdict j34 GO "$HEAD_" - fix/proj-4-held-branch
two_commits fix/proj-35-unsigned; verdict j35 GO "$HEAD_" - fix/proj-35-unsigned 30 no
two_commits fix/proj-36-pr-gone; verdict j36 GO "$HEAD_" - fix/proj-36-pr-gone; GONE="$HEAD_"
two_commits fix/proj-37-deleted; verdict j37 GO "$HEAD_" - fix/proj-37-deleted; g update-ref -d refs/heads/fix/proj-37-deleted
g update-ref refs/heads/fix/proj-38-in-main "$BASE"; verdict j38 GO "$BASE" - fix/proj-38-in-main
two_commits fix/proj-39-long-ago; verdict j39 GO "$HEAD_" - fix/proj-39-long-ago 7200
two_commits fix/proj-49-just-outside; verdict j49 GO "$HEAD_" - fix/proj-49-just-outside 4321
if [ "$CLAIM" -eq 1 ]; then
    want='[101,104,105,108,111,115,122,126,127,130,131]'
    GH=$(jq -c --argjson w "$want" 'map(select(.number | IN($w[])))' <<< "$GH")
    PRS=$(jq -c --argjson w "$want" 'map(select(.n | IN($w[])))' <<< "$PRS")
    for d in "$V"/*; do
        case "${d##*/}" in j31 | j33 | j101 | j104 | j105 | j108 | j111 | j115 | j122 | j126? | j127 | j127b | j130 | j130b) ;; *) rm -rf "$d" ;; esac
    done
fi
printf '%s\n' "$GH" > "$STUB_GH_JSON"

cat > "$T/seed.mjs" <<'SEED'
const [db_, prs, gone] = process.argv.slice(2);
const D = await import(`file://${db_}`);
const R = D.resolveRoot({ create: true });
const db = D.openWriter(R.dbPath, { create: true });
D.migrate(db);
const ts = new Date().toISOString(), repo = 'acme/himmel', fence = { generation: 1, run: 'seed' };
const ev = (kind, subject, body) => ({ ts, kind, subject, actor: 'seed', actor_role: 'ingest', trust: 'claim', source: 'test', pid: 1, host: 'h', body });
const pr = (n, b, h) => ev('pr.seen', `${repo}#${n}`, { repo, number: n, branch: b, author: 'a', is_draft: 0, is_fork: 0, created_at: ts, gh_state: 'open', head: h });
D.transact(db, (tx) => tx.append(ev('state.enable', 'state', { generation: 1, scopes: [] })), { lifecycle: true });
D.acquireLease(db, 'seed');
D.transact(db, (tx) => {
  for (const p of JSON.parse(prs)) tx.append(pr(p.n, p.b, p.h));
  tx.append(pr(136, 'fix/proj-36-pr-gone', gone));
  tx.append(ev('pr.gone', `${repo}#136`, { repo, number: 136 }));
  tx.append(ev('ticket.held', 'PROJ-4', { ticket: 'PROJ-4', kind: 'operator', reason: 'r', owner: 'operator', set_at: ts, review_by: ts, review_synthetic: 0 }));
  tx.cache("UPDATE ingest_runs SET ended=?, outcome='complete', inputs_complete=1 WHERE run='seed'", [ts]);
  tx.cache("INSERT INTO ingest_obs(obs,scope,run,lo,phase,why,ok,complete,rows,skipped,ms) VALUES ('o',?,'seed',?,'assessed',NULL,1,1,1,NULL,1)", [`prs:${repo}`, ts]);
}, { fence });
process.kill(process.pid, 'SIGKILL');
SEED
node "$T/seed.mjs" "$R/scripts/state/db.mjs" "$PRS" "$GONE" 2>&1 | grep -v Warning
listing() { (cd "$T" && find . -type f ! -name '*.db-shm' -exec cksum {} + && find .) | LC_ALL=C sort; }
BEFORE="$(listing)"

OUT=""
board() { OUT="$(PATH="$T/bin:$PATH" "$BASH" "$BOARD" --tsv "$@" 2>"$LOG.err")"; RC=$?; }
field() { awk -F'\t' -v p="$1" -v f="$2" '$3 == p { print $f }' <<< "$OUT"; }
as_at_set_up() {
    local m
    for ((m = $2; m <= $2 + (SECONDS + 2) / 60; m++)); do
        case "$1" in *" $m min ago"*) printf '%s' "${1/ $m min ago/ $2 min ago}"; return ;; esac
    done
    printf '%s' "$1"
}
row() {
    local why; why="$(as_at_set_up "$(field "$1" 9)" 20)"
    same "#$1: $2" "$(field "$1" 1)" "$2"
    case "$why" in *"$3"*) ok "#$1 says why: $3" ;; *) bad "#$1: [$why] does not say [$3]" ;; esac
}
branch_row() { awk -F'\t' -v b="($1)" '$3 == "-" && index($9, b) { print $1 "\t" $9 }' <<< "$OUT"; }
none_moves() { same "$1: every row is UNKNOWN" "$(awk -F'\t' '/^#/ || $1 == "act" { next } { print $1 }' <<< "$OUT" | sort -u)" UNKNOWN; }
finish() {
    rm -f "$LOG.err"
    echo "---"
    [ "$fails" -eq 0 ] || { echo "test-line-board: $fails FAILED"; exit 1; }
    echo "test-line-board: all passed"
    exit 0
}

if [ "$CLAIM" -eq 1 ]; then
    echo "== the rows of the evidence claim"
    board
    same "exit code" "$RC" 0
    same "GO at the tip" "$(branch_row fix/proj-31-tip)" "WAIT"$'\t'"no PR yet (fix/proj-31-tip)"
    same "GO at an older head" "$(branch_row fix/proj-33-older | cut -f1)" NEW-HEAD
    row 101 'MERGE?' "not checked: ready-check, findings, predecessor, contract"
    row 104 WAIT "operator hold of operator"
    row 105 UNKNOWN "no valid mac"
    row 108 WAIT "CI red unit"
    row 111 NEW-HEAD "older head"
    row 115 UNKNOWN "GO file"
    row 122 'MERGE?' "go.sh signed this head; not read again"
    row 126 'MERGE?' "not checked"
    row 127 'MERGE?' "not checked"
    row 130 UNKNOWN "not in the state database yet"
    row 131 WAIT "judge j131 started 20 min ago"
    same "no row says MERGE without ready-check" "$(cut -f1 <<< "$OUT" | grep -cx MERGE)" 0
    export STUB_READY_RC=0 STUB_READY_TEXT='READY-CHECK PASS'
    board --ready-check
    row 122 MERGE "go.sh signed this head; ready-check, findings and predecessor pass now"
    same "only the head that go.sh signed says MERGE" "$(awk -F'\t' '$1 == "MERGE" { print $3 }' <<< "$OUT")" 122
    STUB_FINDINGS_RC=1 board --ready-check
    row 122 WAIT "open finding"
    STUB_PRED=open board --ready-check
    row 122 WAIT "PROJ-1 PROJ-99 open"
    STUB_READY_TEXT='TRUST-PATH: yes\nREADY-CHECK PASS' board --ready-check
    row 122 WAIT "trust path, the GO names no judge"
    STUB_READY_RC=1 STUB_READY_TEXT='[FAIL] 7. coverage' board --ready-check
    row 122 WAIT "[FAIL] 7. coverage"
    HIMMEL_STATE_NOW="$(ago -40)" board
    none_moves "old database read"
    g remote set-url origin https://github.com/other/himmel.git
    board
    none_moves "no read for this repository"
    same "the missing read is named" "$(grep '^# MISSING' <<< "$OUT") $RC" "# MISSING: the state database holds no complete read 3"
    g remote set-url origin https://github.com/acme/himmel.git
    same "no run changed, added or left a file" "$(diff <(printf '%s\n' "$BEFORE") <(listing) 2>&1)" ""
    finish
fi

echo "== one row of the order table each"
board
same "exit code" "$RC" 0
same "the first line says what the board is" "$(head -n 1 <<< "$OUT" | cut -c1-23)" "# A VIEW, NO PERMISSION"
case "$(head -n 1 <<< "$OUT")" in *'Reading began BEFORE-THE-READ,'*) ok "the first line shows when the reading began" ;; *) bad "the first line shows a later time: $(head -n 1 <<< "$OUT")" ;; esac
row 102 UNKNOWN "GitHub shows head aaaaaaaa"
row 117 UNKNOWN "does not list this PR"
row 103 WAIT draft
row 104 WAIT "operator hold of operator"
row 118 WAIT "stop file"
row 105 UNKNOWN "no valid mac"
row 106 WAIT "NO-GO at or after this head"
same "#106 names the judge that refused" "$(field 106 5)" "NO-GO j106b"
row 119 WAIT "NO-GO at or after this head"
row 107 WAIT "conflicts with main"
row 108 WAIT "CI red unit"
row 121 UNKNOWN "marker"
row 109 WAIT "judge j109 asked 20 min ago"
row 110 JUDGE "names the branch, not the PR"
row 111 NEW-HEAD "older head"
same "#111 shows the older answer" "$(field 111 5 | cut -c1-3,12-)" "GO@ j111"
row 112 JUDGE "no answer"
row 123 WAIT "CI none"
row 113 WAIT "CI running"
row 124 WAIT "CI behind"
row 125 WAIT "CI red unit"
row 114 UNKNOWN "no merge state"
row 115 UNKNOWN "GO file"
row 116 UNKNOWN "no ticket"
row 101 'MERGE?' "not checked: ready-check, findings, predecessor, contract"
row 122 'MERGE?' "go.sh signed this head; not read again"
row 126 'MERGE?' "not checked"
row 127 'MERGE?' "not checked"
row 128 WAIT "NO-GO at or after this head"
row 129 'MERGE?' "not checked"
row 130 UNKNOWN "not in the state database yet"
same "#130 has no second row for its branch" "$(grep -c 'proj-30-only-github' <<< "$OUT")" 1
row 131 WAIT "judge j131 started 20 min ago"
row 132 'MERGE?' "not checked"
row 133 JUDGE "no answer"
row 134 WAIT "open thread, approval or a required check"
row 135 'MERGE?' "go.sh signed this head; not read again"
row 137 'MERGE?' "go.sh signed this head; not read again"
row 106 WAIT "the owner owes a new one"
row 138 WAIT "cause ci"
same "#138 asks for no new head" "$(field 138 9 | grep -c 'owes a new')" 0
same "#122 shows its signed GO" "$(field 122 8)" signed
same "two PRs of one ticket are two rows" "$(awk -F'\t' '$2 == "PROJ-1"' <<< "$OUT" | wc -l | tr -d ' ')" 2
row 120 WAIT "CI red"
same "no row says MERGE without ready-check" "$(cut -f1 <<< "$OUT" | grep -cx MERGE)" 0
same "one GitHub read, no ready-check" "$(cat "$LOG")" "gh pr list"

echo "== judged branches without a PR"
same "GO at the tip" "$(branch_row fix/proj-31-tip)" "WAIT"$'\t'"no PR yet (fix/proj-31-tip)"
same "NO-GO at the tip" "$(branch_row fix/proj-32-nogo | cut -f1)" WAIT
same "GO at an older head" "$(branch_row fix/proj-33-older | cut -f1)" NEW-HEAD
same "held ticket" "$(branch_row fix/proj-4-held-branch | cut -c1-18)" "WAIT"$'\t'"operator hold"
same "unsigned GO" "$(branch_row fix/proj-35-unsigned | cut -f1)" UNKNOWN
same "a judge reads the tip" "$(as_at_set_up "$(branch_row fix/proj-40-asked)" 15)" "WAIT"$'\t'"judge j40b started 15 min ago (fix/proj-40-asked)"
for gone in 36-pr-gone 37-deleted 38-in-main 39-long-ago 49-just-outside; do same "no row for $gone" "$(grep -c "proj-$gone" <<< "$OUT")" 0; done

echo "== ready-check"
export STUB_READY_RC=0 STUB_READY_TEXT='READY-CHECK PASS'
: > "$LOG"; board --ready-check
row 122 MERGE "go.sh signed this head; ready-check, findings and predecessor pass now"
row 101 'MERGE?' "not checked: contract, strength of the judge, check 26"
same "only the head that go.sh signed says MERGE" "$(awk -F'\t' '$1 == "MERGE" { print $3 }' <<< "$OUT" | sort | tr '\n' ' ')" "122 135 137 139 "
same "ready-check runs only for the MERGE? rows" "$(sed -n 's/^ready-check .* \([0-9]*\) [0-9a-f]*$/\1/p' "$LOG" | tr '\n' ' ')" "101 122 126 127 129 132 135 137 139 "
same "a signed head is checked with its contract" "$(grep -c '^ready-check --require-contract --contract yes 122 ' "$LOG")" 1
same "no TRUST-PATH yes: the findings check is told no" "$(grep -c '^findings check 101 [0-9a-f]* --trust-path no$' "$LOG")" 1
export STUB_READY_TEXT='TRUST-PATH: yes\nREADY-CHECK PASS'
: > "$LOG"; board --ready-check
same "TRUST-PATH yes reaches the findings check" "$(grep -c '^findings check 101 [0-9a-f]* --trust-path yes$' "$LOG")" 1
row 135 WAIT "trust path, the GO names no judge"
row 139 WAIT "trust path, the GO names no judge"
row 137 MERGE "go.sh signed this head"
row 101 'MERGE?' "not checked: contract"
export STUB_READY_TEXT='TRUST-PATH: no\nREADY-CHECK PASS'
board --ready-check
row 135 MERGE "go.sh signed this head"
STUB_FINDINGS_RC=1 board --ready-check
row 122 WAIT "open finding"
STUB_FINDINGS_RC=2 board --ready-check
row 122 UNKNOWN "findings could not be read"
STUB_PRED=open board --ready-check
row 122 WAIT "PROJ-1 PROJ-99 open"
row 122 WAIT "go.sh signed this head, perhaps with --pred-override"
STUB_PRED=unreadable board --ready-check
row 122 UNKNOWN "predecessor ticket could not be read"
export STUB_READY_RC=1 STUB_READY_TEXT='[PASS] 1. x\n[FAIL] 7. coverage\nREADY-CHECK FAIL'
board --ready-check
row 101 WAIT "[FAIL] 7. coverage"
export STUB_READY_RC=2 STUB_READY_TEXT='ready-check: no verdict within the 150 s deadline'
board --ready-check
row 101 UNKNOWN "no verdict within"

echo "== sources that cannot be read"
HIMMEL_STATE_NOW="$(ago -40)" board
none_moves "old database read"
row 101 UNKNOWN "min old"
HIMMEL_STATE_DB_DIR="$T/scratch/none" board
none_moves "no database"
case "$OUT" in *"no database at"*) ok "it names the missing database" ;; *) bad "the missing database is not named: $OUT" ;; esac
STUB_GH_FAIL=1 board
row 101 UNKNOWN "GitHub was not readable"
same "no GitHub: a branch may have a PR by now" "$(branch_row fix/proj-31-tip)" "UNKNOWN"$'\t'"GitHub was not readable (fix/proj-31-tip)"
mkdir -p "$T.root/u/himmel"; : > "$T.root/u/himmel/verdicts"
HANDOVER_DIR="$T.root" board
rm -rf "$T.root"
row 101 UNKNOWN "cannot read the verdict folder"

HIMMELCTL_CACHE_DIR="$T/scratch/none" board
row 112 UNKNOWN "a running judge is not seen"
same "a missing source ends with 3" "$RC" 3
g remote set-url origin https://github.com/other/himmel.git
board
g remote set-url origin https://github.com/acme/himmel.git
none_moves "no read for this repository"
same "the missing read is named" "$(grep '^# MISSING' <<< "$OUT") $RC" "# MISSING: the state database holds no complete read 3"

echo "== output and arguments"
TABLE="$("$BASH" "$BOARD" 2>/dev/null)"
same "the table shows short heads" "$(awk '$3 == 101 { print length($4) }' <<< "$TABLE")" 10
"$BASH" "$BOARD" --merge >/dev/null 2>&1; same "an unknown option is refused" "$?" 2
same "no run changed, added or left a file" "$(diff <(printf '%s\n' "$BEFORE") <(listing))" ""
finish
