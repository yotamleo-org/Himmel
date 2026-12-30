#!/usr/bin/env bash
# Promise: a disputed Critical or Important stays a pushback and still passes promote, but only while a judge's signed GO at exactly that head carries its pushback-upheld line with the finding's full head.
# Layer: shell behaviour suite over the real scripts, a scratch repo, a scratch ledger and signed scratch verdicts. Nearest test: test-cr-disposition.sh proves the reader at the merge, not that the certificate asks it.
# Seen failing: on the base every "passes" row is red (runs recorded in the PR).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
LIB="$HERE/../lib"
DISP="$HERE/../handover/chief-kit/cr-disposition.sh"
unset HIMMEL_REPO GH_CMD CR_LEDGER GH_REPO CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK
for variable in "${!GIT_@}"; do unset "$variable"; done

tmp="$(mktemp -d -t upheld-pushback.XXXXXX)" || exit 1
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd "$tmp" && pwd -P)"
export HOME="$tmp/home" USER_SLUG=u HANDOVER_DIR="$tmp/root" GH_READ_QUIET=1 HIMMEL_POLICY_FOLLOWS_HOME=1
mkdir -p "$HOME/.config/himmel" "$HANDOVER_DIR" "$tmp/bin"
export GH_READ_ENV_ROOT="$HOME"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    "pr list --head feat/x --state open --json number"*) [ "${STUB_PR:-}" != fail ] || exit 1; [ -z "${STUB_PR:-}" ] || printf '%s\n' "$STUB_PR"; exit 0 ;;
esac
exit 1
STUB
chmod +x "$tmp/bin/gh"
export PATH="$tmp/bin:$PATH"

fails=0
out=""
eq() { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: got [$2], want [$3]: $(printf '%s' "$out" | tail -n 4 | tr '\n' '|')"; fails=$((fails + 1)); fi; }
has() { case "$out" in *"$2"*) echo "ok - $1" ;; *) echo "FAIL - $1: no [$2] in: $out"; fails=$((fails + 1)) ;; esac; }

repo="$tmp/repo"
git init -q -b feat/x "$repo" && cd "$repo" || exit 1
git config user.email t@example.invalid
git config user.name t
for n in 1 2 3; do printf '%s\n' "$n" > f.sh; git add f.sh; git commit -q -m "c$n" || exit 1; done
H1="$(git rev-parse HEAD~2)"; H2="$(git rev-parse HEAD~1)"; H3="$(git rev-parse HEAD)"
git reset -q --hard "$H2"
ledger="$repo/.git/cr-critic-scores.jsonl"

bucket="$(basename "$(dirname "$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)")" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
scope="u/$bucket"
VD="$HANDOVER_DIR/$scope/verdicts"

rec() {
    local qid="$1" word="$2" head="$3" bind="$4" line="$5" f mac
    f="$VD/$qid/judge.md"
    mkdir -p "${f%/*}"
    # shellcheck disable=SC2016
    printf '# VERDICT %s - judge\n\nwriter-session: native-fixture\nwritten-at: 2026-12-24T01:00:00Z\n\n## Verdict\n\n**%s** for head `%s`.\n\n%s\nmodel: claude-opus-5-5\neffort: high\n%s\n%s\n\n## Evidence checked\n\ne\n' \
        "$qid" "$word" "$head" "$bind" "${6:+$6
}" "$line" > "$f"
    # shellcheck disable=SC2016,SC2094
    mac="$(bash -c '. "$1"; go_verdict_mac "$2" "$3" judge' _ "$LIB/go-gate.sh" "$scope" "$qid" < "$f")" || exit 1  # read-sink-ok: this suite's own verdict fixture
    printf 'mac: %s\n' "$mac" >> "$f"
}
fresh() { rm -rf "$VD"; printf '{"kind":"avail","branch":"feat/x","head":"%s","model":"codex","status":"ok"}\n' "$H2" > "$ledger"; }
finding() { printf '{"kind":"finding","branch":"feat/x","head":"%s","model":"codex","finding_id":"%s","severity":"%s","file":"f.sh","line":1,"verdict":"%s","reason_code":"by-design","reason":"f.sh:1 does this on purpose"}\n' "$2" "$1" "$3" "${4:-pushback}" >> "$ledger"; }
promote() { rc=0; out="$(bash "$HERE/review-round.sh" promote --branch feat/x --head "$H2" 2>&1)" || rc=$?; }
gate() { promote; eq "$1" "$rc" "$2"; }
ruled() { rc=0; out="$(bash "$DISP" ruled "$@" 2>&1)" || rc=$?; }

export STUB_PR=""
B="branch: feat/x" P="pr: 93
branch: feat/x"
for at in "earlier head:$H1:3" "this head:$H2:4"; do
    IFS=: read -r where FH no <<< "$at"
    for sev in crit imp; do
        n="$sev at $where" K="codex-1@$FH"
        fresh; finding codex-1 "$FH" "$sev"
        gate "$n, no judge paper is refused" "$no"
        rec J1 GO "$H2" "$B" "$K pushback-upheld"
        gate "$n, upheld at the uploaded head passes" 0
        has "$n, upheld: the line names the judge" "skip-terminal codex-1@${FH:0:8} (verdict=pushback, upheld by judge J1)"
        eq "$n, upheld: the ledger still says pushback" "$(grep -c '"verdict":"pushback"' "$ledger"):$(grep -c '"kind":"amend"' "$ledger")" "1:0"
        fresh; finding codex-1 "$FH" "$sev"; rec J1 GO "$H1" "$B" "$K pushback-upheld"
        gate "$n, a GO at an earlier head is refused" "$no"
        fresh; finding codex-1 "$FH" "$sev"; rec J1 GO "$H3" "$B" "$K pushback-upheld"
        gate "$n, a GO at a later head is refused" "$no"
        fresh; finding codex-1 "$FH" "$sev"; rec J1 GO "$H2" "$B" "$K pushback-upheld"; sed -i.bak 's/^mac: .*/mac: 00/' "$VD/J1/judge.md"; rm -f "$VD/J1/judge.md.bak"
        gate "$n, an unsigned GO is refused" "$no"
        fresh; finding codex-1 "$FH" "$sev"; rec J1 NO-GO "$H2" "$B" "$K pushback-upheld"
        gate "$n, a NO-GO is refused" "$no"
        fresh; finding codex-1 "$FH" "$sev"; rec J1 GO "$H2" "$B" "$K pushback-upheld"; rec J2 NO-GO "$H2" "$B" "class: other"
        gate "$n, another judge's NO-GO refuses" "$no"
        fresh; finding codex-1 "$FH" "$sev"; rec J1 GO "$H2" "$B" "codex-1@${FH:0:12} pushback-upheld"
        gate "$n, a short finding head on the line is refused" "$no"
        fresh; finding codex-1 "$FH" "$sev"; rec J1 GO "$H2" "$B" "codex-2@$FH pushback-upheld"
        gate "$n, a line for another finding is refused" "$no"
        fresh; finding codex-1 "$FH" "$sev"; rec J1 GO "$H2" "$B" "codex-1@$H3 pushback-upheld"
        gate "$n, a line for another finding head is refused" "$no"
        fresh; finding codex-1 "$FH" "$sev"; rec J1 GO "$H2" "$B" "$K pushback-fixed"
        gate "$n, pushback-fixed does not uphold" "$no"
        for q in go-pr-93 dsk1 lane-pr93; do
            fresh; finding codex-1 "$FH" "$sev"
            lane=""; [ "$q" != lane-pr93 ] || lane='lane-rubric: R1-R4'
            rec "$q" GO "$H2" "$B" "$K pushback-upheld" "$lane"
            gate "$n, a paper signed as $q, no judge, is refused" "$no"
        done
    done
done

fresh; finding codex-1 "$H1" crit; finding codex-2 "$H1" imp
rec J1 GO "$H2" "$B" "codex-1@$H1 pushback-upheld"
gate "one of two disputed findings upheld is refused" 3
has "one of two: the other one is named" "codex-2"

fresh; finding codex-1 "$H1" crit agreed
rec J1 GO "$H2" "$B" "codex-1@$H1 pushback-upheld"
promote; eq "the line does not open an agreed finding" "$([ "$rc" -ne 0 ] && echo refused)" refused

K="codex-1@$H1"
export STUB_PR=93
fresh; finding codex-1 "$H1" crit; rec J1 GO "$H2" "$B" "$K pushback-upheld"
gate "an open PR needs the paper bound to it" 3
rec J1 GO "$H2" "$P" "$K pushback-upheld"
gate "an open PR and a paper bound to it passes" 0
STUB_PR=94
gate "a paper bound to another PR is refused" 3
STUB_PR=fail
gate "GitHub cannot be read: refused" 3
STUB_PR=""
gate "no open PR and a paper bound to one is refused" 3
rec J1 GO "$H2" "branch: feat/y" "$K pushback-upheld"
gate "a paper of another branch is refused" 3
STUB_PR=93
rec J1 GO "$H2" "$P" "$K pushback-upheld" "delta: no-op"
gate "a delta no-op paper carries no line over" 3

rec J1 GO "$H2" "$P" "$K pushback-upheld"
ruled 93 "$H2" "$K"; eq "ruled by PR number" "$rc:$out" "0:upheld $K J1"
ruled branch:feat/x "$H2" "$K"; eq "ruled by branch" "$rc:$out" "0:upheld $K J1"
ruled 93 "$H2" "$K" "codex-9@$H1"; eq "ruled with one line missing exits 1" "$rc" 1
ruled 93 "$H2" "codex-1@${H1:0:12}"; eq "ruled with a short finding head exits 1" "$rc" 1
ruled 93 "$H2"; eq "ruled with no finding is a usage error" "$rc" 2
ruled 93 "$H2" "codex-1"; eq "ruled with no finding head is a usage error" "$rc" 2

echo "---"
[ "$fails" -eq 0 ] || { echo "FAIL - test-upheld-pushback.sh ($fails failure(s))"; exit 1; }
echo "PASS - test-upheld-pushback.sh"
