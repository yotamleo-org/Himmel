#!/usr/bin/env bash
# test-checks-batch4b.sh — the batch 4B check scripts under scripts/proof/checks/himmel: the file
# contract of each, one fixture run of each per outcome (pass, fail, not yet), and one pass
# through run.sh. Exit: 0 = all pass, 1 = a case failed.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REAL="$(cd "$HERE/../.." && pwd)"
SRC="$HERE/checks"
FAILED=0
check() {
    if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (want '$2', got '$3')"; FAILED=$((FAILED + 1)); fi
}

# shellcheck source=../lib/git-clean.sh
. "$REAL/scripts/lib/git-clean.sh"
git_env_scrub
# shellcheck source=../lib/timeout-bin.sh
. "$REAL/scripts/lib/timeout-bin.sh"
[ -n "$_TIMEOUT_BIN" ] || { echo "SKIP no GNU timeout: the runner runs no check without one"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP no jq"; exit 0; }
command -v node >/dev/null 2>&1 || { echo "SKIP no node"; exit 0; }

W="$(mktemp -d -t proof-checks4b.XXXXXX)" || exit 1
W="$(cd "$W" && pwd -P)" || exit 1
trap 'rm -rf "$W"' EXIT
unset HANDOVER_DIR USER_SLUG HIMMEL_BUCKET_DIR HIMMEL_PROOF_STATE_DIR

NAMES="12047 11985 11570 10725 11508"
FILES=()
for n in $NAMES; do
    [ -f "$SRC/himmel/$n.sh" ] || { echo "FAIL $n.sh is shipped"; FAILED=$((FAILED + 1)); continue; }
    FILES+=("$SRC/himmel/$n.sh")
done

for f in "${FILES[@]}"; do
    name="$(basename "$(dirname "$f")")/$(basename "$f")"
    check "$name is named for a project and a number" 1 "$(printf '%s\n' "$name" | grep -c -E '^[a-z][a-z0-9]*/[0-9]+\.sh$')"
    check "$name opens with the env bash line" '#!/usr/bin/env bash' "$(sed -n 1p "$f")"
    check "$name has one expires day" 1 "$(grep -c -E '^# expires: [0-9]{4}-[0-9]{2}-[0-9]{2}$' "$f")"
    check "$name needs the station" 1 "$(grep -c -E '^# needs: station$' "$f")"
    check "$name parses" 0 "$(bash -n "$f" >/dev/null 2>&1; echo $?)"
    check "$name names no ticket key" 0 "$(grep -c -E '[A-Z][A-Z0-9]+-[0-9]+' "$f")"
    check "$name has no tmp literal" 0 "$(grep -c -F -- "$(printf '/%s' tmp)" "$f")"
    check "$name starts no Claude session" 0 "$(grep -c -E '(^|[^a-z])claude( |$)' "$f")"
done

one() { printf '%s' "$SRC/himmel/$1.sh"; }
key_of() { printf '%s-%s' "$(basename "$(dirname "$1")" | tr '[:lower:]' '[:upper:]')" "$(basename "$1" .sh)"; }
JQDIR="$(dirname "$(command -v jq)")"
NODEDIR="$(dirname "$(command -v node)")"
PATHX="$JQDIR:$NODEDIR:/usr/bin:/bin"

run_check() {
    local f="$1" cwd="$2" home="$3" bucket="$4" path="$5" tmp
    tmp="$(mktemp -d "$W/run.XXXXXX")" || return 99
    (cd "$cwd" && env -i PATH="$path" HOME="$home" LANG=C TMPDIR="$tmp" PROOF_BUCKET="$bucket" \
        "$_TIMEOUT_BIN" -k 5 60 bash "$f" < /dev/null > "$W/out" 2>&1)
}
rc_of() { run_check "$@"; echo "$?"; }
out_has() { grep -c -F -- "$1" "$W/out"; }

F="$(one 12047)"
FH="$W/h47"; FB="$W/b47"; FD="$W/d47"
mkdir -p "$FH" "$FB" "$FD"
fake_date() { printf '#!/bin/sh\necho %s\n' "$1" > "$FD/date"; chmod +x "$FD/date"; }
put_v() {
    local qid="$1" name="$2" verdict="$3" pr="$4" head="$5" at="$6"
    mkdir -p "$FB/verdicts/$qid"
    # shellcheck disable=SC2016
    printf '# VERDICT %s - %s\n\nwriter-session: s\nwritten-at: %s\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: %s\nmodel: m\n' "$qid" "$name" "$at" "$verdict" "$head" "$pr" > "$FB/verdicts/$qid/$name.md"
}
H1=1111111111111111111111111111111111111111
H2=2222222222222222222222222222222222222222
fake_date 2026-12-08
check "verdicts: no verdicts folder is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$FD:$PATHX")"
mkdir -p "$FB/verdicts"
check "verdicts: no record in the week is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$FD:$PATHX")"
put_v ja judge NO-GO 100 "$H1" 2026-12-01T10:00:00Z
put_v jb judge GO 100 "$H2" 2026-12-02T10:00:00Z
check "verdicts: one NO-GO at a head, then a GO at the next, passes" 0 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$FD:$PATHX")"
check "verdicts: the evidence counts the records" 1 "$(out_has '2 verdict records written since 2026-11-30, 1 of them NO-GO')"
put_v ja delta NO-GO 100 "$H1" 2026-12-03T10:00:00Z
check "verdicts: the same judge twice at one head passes" 0 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$FD:$PATHX")"
put_v jc judge NO-GO 100 "$H1" 2026-12-04T10:00:00Z
check "verdicts: a second judge's NO-GO at the same head fails" 1 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$FD:$PATHX")"
check "verdicts: the evidence names the PR and both judges" 1 "$(out_has "PR 100 $H1 NO-GO from ja jc")"
put_v jc judge NO-GO 100 "$H2" 2026-12-04T10:00:00Z
check "verdicts: two NO-GO at different heads pass" 0 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$FD:$PATHX")"
put_v jc judge NO-GO 100 "$H1" 2026-11-20T10:00:00Z
check "verdicts: a repeat written before the window does not count" 0 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$FD:$PATHX")"
put_v jc judge NO-GO 100 "$H1" 2026-12-04T10:00:00Z
printf '# VERDICT jd - judge\n\nwritten-at: 2026-12-04T10:00:00Z\n\nno verdict line here\n' > "$FB/verdicts/ja/odd.md"
check "verdicts: a recent record with no verdict line is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$FD:$PATHX")"
# shellcheck disable=SC2016
printf '# VERDICT je - judge\n\n## Verdict\n\n**NO-GO** for head `%s`.\n\npr: 300\n' "$H1" > "$FB/verdicts/ja/odd.md"
check "verdicts: a recent record with no written-at line is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$FD:$PATHX")"
rm "$FB/verdicts/ja/odd.md"
fake_date 2026-12-06
check "verdicts: before the week is over a repeat is still not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$FD:$PATHX")"

F="$(one 11985)"
FH="$W/h85"; FB="$W/b85"
PLUG="$FH/.claude/plugins/cache/himmel/himmel-ops"
mkdir -p "$FB"
check "hook runner: no plugin installed is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
mkdir -p "$PLUG/0.1.0/hooks"
check "hook runner: an installed plugin with no runner is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
printf 'process.stdout.write(require("fs").readFileSync(process.env.CLAUDE_PLUGIN_ROOT + "/reply.txt", "utf8"));\n' > "$PLUG/0.1.0/hooks/run-hook-with-bash.js"
printf '#!/usr/bin/env bash\nexit 0\n' > "$PLUG/0.1.0/hooks/guard-rm-writes.sh"
check "hook runner: a guard with no signer mode is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
printf '#!/usr/bin/env bash\n# HIMMEL_SIGNER mode\nexit 0\n' > "$PLUG/0.1.0/hooks/guard-rm-writes.sh"
printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"signer write-deny: signer-env"}}' > "$PLUG/0.1.0/reply.txt"
check "hook runner: the signer deny text passes" 0 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
check "hook runner: the evidence quotes the text" 1 "$(out_has 'signer write-deny: signer-env')"
printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"some other deny"}}' > "$PLUG/0.1.0/reply.txt"
check "hook runner: a deny without the signer text fails" 1 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
printf '{}\n' > "$PLUG/0.1.0/reply.txt"
check "hook runner: an allowed call fails" 1 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"

F="$(one 11570)"
FC="$W/c70"
CMDS="afk-shift check-ci clean clean_garden context-hop fork-resync graph-publish graph-refresh handover-flush handover-pr-open luna-backfill profile prose-audit"
put_cmds() {
    local n
    rm -rf "$FC/.claude"
    mkdir -p "$FC/.claude/commands"
    for n in $CMDS; do
        printf -- '---\ndescription: a command\nargument-hint: "[--a] [--b]"\n---\nbody\n' > "$FC/.claude/commands/$n.md"
    done
}
mkdir -p "$FC" "$W/h70" "$W/b70"
check "argument hints: no commands folder is not yet" 2 "$(rc_of "$F" "$FC" "$W/h70" "$W/b70" "$PATHX")"
put_cmds
check "argument hints: 13 quoted hints pass" 0 "$(rc_of "$F" "$FC" "$W/h70" "$W/b70" "$PATHX")"
check "argument hints: the evidence counts them" 1 "$(out_has '13 of 13 commands carry a quoted argument-hint')"
printf -- '---\ndescription: a command\nargument-hint: [--a] [--b]\n---\nbody\n' > "$FC/.claude/commands/profile.md"
check "argument hints: an unquoted hint fails" 1 "$(rc_of "$F" "$FC" "$W/h70" "$W/b70" "$PATHX")"
check "argument hints: the evidence names it" 1 "$(out_has 'profile: argument-hint is not a quoted value')"
put_cmds
printf -- '---\ndescription: a command\nargument-hint: "[--a]"\nbody never closes\n' > "$FC/.claude/commands/profile.md"
check "argument hints: a header that never closes fails" 1 "$(rc_of "$F" "$FC" "$W/h70" "$W/b70" "$PATHX")"
put_cmds
printf -- '---\ndescription: a command\n---\nargument-hint: "[--a]"\n' > "$FC/.claude/commands/profile.md"
check "argument hints: a hint outside the header fails" 1 "$(rc_of "$F" "$FC" "$W/h70" "$W/b70" "$PATHX")"
put_cmds
rm "$FC/.claude/commands/clean.md"
check "argument hints: a missing command file fails" 1 "$(rc_of "$F" "$FC" "$W/h70" "$W/b70" "$PATHX")"
put_cmds
printf -- '---\ndescription: a command\nargument-hint: '"'"'[--m "x"]'"'"'\n---\nbody\n' > "$FC/.claude/commands/context-hop.md"
check "argument hints: a single-quoted hint passes" 0 "$(rc_of "$F" "$FC" "$W/h70" "$W/b70" "$PATHX")"

F="$(one 10725)"
FH="$W/h25"; FB="$W/b25"
DEC="$FB/specs/decisions"
mkdir -p "$FH" "$FB"
put_rec() {
    printf '%b' "$2" > "$DEC/verbatim-decision-$1-operator-12-05-x.txt"
}
GOOD='Question: which way\nAsked: 2026-12-05\nAsk: pick one\nOption: yes = go ahead\nOption: no = stop\n\nyes\n'
check "short answer: no decisions folder is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
mkdir -p "$DEC"
printf 'plain operator words\n' > "$DEC/verbatim-decision-1-operator-12-05-x.txt"
check "short answer: a file with no question block is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
put_rec 2 'Question: which way\nAsk: pick one\nOption: yes = go ahead\nOption: no = stop\n'
check "short answer: a question still waiting for its answer is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
put_rec 3 "$GOOD"
touch -t 202611010000 "$DEC/verbatim-decision-3-operator-12-05-x.txt"
check "short answer: a record older than 11-27 is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
put_rec 3 "$GOOD"
check "short answer: an answered question passes" 0 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
check "short answer: the evidence names the record" 1 "$(out_has 'verbatim-decision-3-operator-12-05-x.txt')"
put_rec 4 'Question: which way\nAsk: pick one\nOption: yes = go ahead\nOption: no = stop\n\nmaybe\n'
check "short answer: an answer that is no listed option fails" 1 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
check "short answer: the evidence names the bad record" 1 "$(out_has 'malformed question record: verbatim-decision-4-operator-12-05-x.txt')"
put_rec 4 'Question: which way\nAsk: pick one\nOption: yes go ahead\nOption: no = stop\n\nyes\n'
check "short answer: an option line with no meaning fails" 1 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"

F="$(one 11508)"
FH="$W/h08"; FB="$W/b08"; FC="$W/c08"; FD="$W/d08"
FORK="$FH/.himmel/qmd-fork"
mkdir -p "$FB" "$FC/scripts/lib" "$FORK" "$FD"
git -C "$FORK" init -q
git -C "$FORK" -c user.name=t -c user.email=t@t commit -q --allow-empty -m fork
PIN="$(git -C "$FORK" rev-parse HEAD)"
# shellcheck disable=SC2016
printf '_qmd_fork_ref() { printf '"'"'%%s\\n'"'"' "${QMD_FORK_REF:-%s}"; }\n' "$PIN" > "$FC/scripts/lib/qmd-bin.sh"
printf '#!/bin/sh\n[ -f "%s/embedding" ] && echo 4242\n' "$W" > "$FD/pgrep"
chmod +x "$FD/pgrep"
put_qmd() {
    printf '#!/usr/bin/env bash\n%s\nexit %s\n' "$2" "$1" > "$FC/scripts/lib/qmd-bounded.sh"
}
P08="$FD:$PATHX"
rm -f "$W/embedding"
put_qmd 0 'echo "a result line"'
mv "$FORK" "$FORK.away"
check "qmd embed: no fork checkout is not yet" 2 "$(rc_of "$F" "$FC" "$FH" "$FB" "$P08")"
mv "$FORK.away" "$FORK"
git -C "$FORK" -c user.name=t -c user.email=t@t commit -q --allow-empty -m moved
check "qmd embed: a fork HEAD that is not the pin is not yet" 2 "$(rc_of "$F" "$FC" "$FH" "$FB" "$P08")"
git -C "$FORK" reset -q --hard "$PIN"
check "qmd embed: no embed running is not yet" 2 "$(rc_of "$F" "$FC" "$FH" "$FB" "$P08")"
touch "$W/embedding"
check "qmd embed: a clean query beside a running embed passes" 0 "$(rc_of "$F" "$FC" "$FH" "$FB" "$P08")"
put_qmd 75 'echo "qmd: the index is locked by another qmd process" >&2'
check "qmd embed: a locked index fails" 1 "$(rc_of "$F" "$FC" "$FH" "$FB" "$P08")"
put_qmd 0 'echo "a result line"; echo "CREATE TABLE x" >&2'
check "qmd embed: a schema excerpt on stderr fails" 1 "$(rc_of "$F" "$FC" "$FH" "$FB" "$P08")"
put_qmd 75 'rm -f '"$W"'/embedding; echo "qmd: the index is locked" >&2'
check "qmd embed: an embed that ended mid-query is not yet" 2 "$(rc_of "$F" "$FC" "$FH" "$FB" "$P08")"
rm -f "$W/embedding"

P="$W/primary"
KIT="$P/scripts/handover/chief-kit"
mkdir -p "$P/scripts/lib" "$KIT" "$P/scripts/proof/checks" "$W/jira" "$P/.claude/commands"
cp "$REAL"/scripts/lib/*.sh "$REAL"/scripts/lib/*.tsv "$P/scripts/lib/"
cp "$HERE/run.sh" "$P/scripts/proof/run.sh"
cp -R "$SRC"/. "$P/scripts/proof/checks/"
cp "$REAL/scripts/handover/chief-kit/owe.sh" "$KIT/owe.sh"
for n in $CMDS; do
    printf -- '---\ndescription: a command\nargument-hint: "[--a]"\n---\nbody\n' > "$P/.claude/commands/$n.md"
done
cat > "$W/jira-stub" <<'SH'
#!/usr/bin/env bash
case "$1" in
    comments) cat "$JIRA_DIR/$2" 2>/dev/null; exit 0 ;;
    comment) printf '%s\n' "$3" >> "$JIRA_DIR/$2" ;;
    *) echo "unexpected $*" >> "$JIRA_DIR/unexpected" ;;
esac
SH
chmod +x "$W/jira-stub"
git init -q "$P"
git -C "$P" add -A
git -C "$P" -c user.name=t -c user.email=t@t commit -q -m fixture
git -C "$P" update-ref refs/remotes/origin/main HEAD

K70="$(key_of "$(one 11570)")"
EH="$W/home-e2e"
EB="$W/state/tester/primary"
mkdir -p "$EH" "$EB"
bash "$KIT/owe.sh" add --bucket "$EB" --chief tester --kind proof --key "$K70" --text "$K70 live proof" > /dev/null
open_n() {
    bash "$KIT/owe.sh" list --bucket "$EB" --json | jq --arg k "$1" '[.[] | select(.key == $k)] | length'
}
(cd "$W" && HOME="$EH" HIMMEL_BUCKET_DIR="$EB" OWE_JIRA_CLI="$W/jira-stub" JIRA_DIR="$W/jira" OWE_NOW_EPOCH=1796126400 \
    bash "$P/scripts/proof/run.sh" > "$W/run-out" 2>&1)
check "run.sh exits 0 over the committed checks" 0 "$?"
check "run.sh closes the argument hint row" 0 "$(open_n "$K70")"
check "run.sh reports one PASS line for it" 1 "$(grep -c -F "$K70 PASS" "$W/run-out")"

[ "$FAILED" -eq 0 ] || { echo "$FAILED case(s) failed"; exit 1; }
echo "all cases passed"
