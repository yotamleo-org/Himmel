#!/usr/bin/env bash
# Promise: The chief hears once about each missing approval even after several days between checks.
set -uo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=../lib/prim.sh
. "$SRC/../lib/prim.sh" || exit 1
T=$(tmpdir) || exit 1
trap 'rm -rf "$T"' EXIT
export HOME="$T/home" HANDOVER_DIR="$T/root" CP_STATE_DIR="$T/cp" GH_READ_ENV_ROOT="$T/tokens" READTOK=ghp_READTOKEN0123456789
unset GH_TOKEN GITHUB_TOKEN HIMMEL_QUOTA_DIR GH_READ_ENV_KEYRING GH_READ_TIMEOUT GH_READ_OFF GH_READ_NO_MAIN_FALLBACK GH_READ_REFUSED_FILE GH_READ_USED_FILE
mkdir -p "$T/tree/scripts/handover" "$T/tree/scripts/t3" "$T/tree/scripts/lib" "$T/bin" "$HOME" "$HANDOVER_DIR/.locks/go" "$CP_STATE_DIR" "$GH_READ_ENV_ROOT"
printf 'himmel_github_token_vm2=%s\n' "$READTOK" >"$GH_READ_ENV_ROOT/.env"
cp "$SRC/unrecorded-merges.sh" "$T/tree/scripts/handover/"
cp "$SRC"/../lib/*.sh "$T/tree/scripts/lib/"
cat >"$T/tree/scripts/t3/t3-send.sh" <<EOF
#!/usr/bin/env bash
[ ! -e "$T/send.fail" ] || exit 1
{ printf '%s ' "\$3"; cat; } >>"$T/sent"
EOF
export T
cat >"$T/bin/gh" <<'EOF' || exit 1
#!/usr/bin/env bash
who=main id=1
[ "${GH_TOKEN:-}" != "$READTOK" ] || who=read id=2
if [ "$*" = 'api -i user' ]; then echo "{\"id\": $id}"; exit 0; fi
echo "$who $*" >>"$T/asked"
if [ -e "$T/refuse" ] && grep -qEf "$T/refuse" <<<"$who $*"; then echo 'gh: HTTP 403: API rate limit exceeded' >&2; exit 1; fi
case "$*" in
    'repo view'*) if [ -e "$T/private" ]; then echo 'owner/repo main true'; else echo 'owner/repo main false'; fi ;;
    'pr list'*)
        if [ -e "$T/private" ] && [ "$who" = read ]; then echo '[]'; exit 0; fi
        echo "$*" >>"$T/listed"
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --search) search=$2; shift ;;
                --limit) limit=$2; shift ;;
            esac
            shift
        done
        case "$search" in
            merged:*..*)
                range=${search%% *}
                range=${range#merged:}
                from=${range%..*}
                to=${range#*..} ;;
            merged:\>=*) from=${search%% *}; from=${from#merged:>=}; to=Z ;;
            sort:updated-desc) from=''; to=Z ;;
            *) exit 1 ;;
        esac
        jq --arg lo "$from" --arg hi "$to" --argjson n "$limit" '
            map(select(.mergedAt >= $lo and .mergedAt <= $hi))
            | sort_by(.updatedAt) | reverse | .[:$n]' "$T/list.json" ;;
    *contents/scripts/ci/ci-trust-paths.txt*) printf '# list\n^scripts/hooks/\n' ;;
    *pulls/*/files*) [ ! -e "$T/files.fail" ] || exit 1; cat "$T/files" ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$T/bin/gh" || exit 1
export PATH="$T/bin:$PATH"
[ "$(command -v gh)" = "$T/bin/gh" ] || exit 1
echo '{"v":1,"chiefs":{"c":{"nwo":"owner/repo","mode":"t3","primary":true,"state":"active","threadId":"chief-thread"}}}' >"$CP_STATE_DIR/chief-target.json"

A=$(printf 'a%.0s' $(seq 40)) B=$(printf 'b%.0s' $(seq 40))
merged() {
    jq -n --arg a "$A" --arg b "$B" 'now | floor as $t |
        [range(1;3) as $i | ($t - 180 + $i * 60 | todate) as $at |
        {number:$i, headRefOid:([$a,$b][$i-1]), mergedAt:$at, updatedAt:$at, changedFiles:1}]' >"$T/list.json" || exit 1
}
record() { printf 'pr=%s\nhead=%s\n%s' "$1" "$2" "${3:-}" >"$HANDOVER_DIR/.locks/go/$1.$2"; }
fresh() { rm -f "$T/sent" "$T/listed" "$T/asked" "$T/refuse" "$T/private" "$T/send.fail" "$T/files.fail" "$CP_STATE_DIR/unrecorded-merges.state" "$HANDOVER_DIR"/.locks/go/*; merged; printf 'docs/a.md\t\n' >"$T/files"; }
FAIL=0
run() { out=$(bash "$T/tree/scripts/handover/unrecorded-merges.sh" "$@" 2>&1); rc=$?; }
want() { if [ "$rc" -eq "$1" ]; then return 0; fi; FAIL=1; echo "FAIL: $2: want rc $1, got $rc: $out" >&2; }
has() { grep -qF -- "$2" <<<"$1" || { FAIL=1; echo "FAIL: $3: no '$2' in: $1" >&2; }; }
sends() { local n=0; [ ! -e "$T/sent" ] || n=$(grep -c . "$T/sent"); [ "$n" -eq "$1" ] || { FAIL=1; echo "FAIL: $2: want $1 messages, got $n" >&2; }; }

fresh; record 1 "$A"; record 2 "$B"; run
want 0 "all recorded"; sends 0 "all recorded"
for kind in 'repo view' 'pr list' 'api .*contents/' 'api .*pulls/2/files'; do
    grep -qE "^read $kind" "$T/asked" || { FAIL=1; echo "FAIL: '$kind' was not asked on the read token" >&2; }
done
if grep '^main ' "$T/asked" >&2; then FAIL=1; echo "FAIL: a read went to the main account while the read token answers" >&2; fi

for kind in 'repo view' 'pr list' 'api .*contents/' 'api .*pulls/'; do
    fresh; record 1 "$A"; record 2 "$B"; echo "$kind" >"$T/refuse"; run
    want 2 "refused: $kind"; sends 0 "refused: $kind"
    grep -qi 'not checked: ' <<<"$out" || { FAIL=1; echo "FAIL: refused: $kind: not named: $out" >&2; }
    if grep -q '^cursor ' "$CP_STATE_DIR/unrecorded-merges.state" 2>/dev/null; then FAIL=1; echo "FAIL: refused: $kind: the time was saved" >&2; fi
done

fresh; record 1 "$A"; echo '^read ' >"$T/refuse"; run
want 1 "a refused read token passes the read to the main account"; sends 1 "a refused read token"

fresh; record 1 "$A"; : >"$T/private"; run
want 1 "a private repository is searched on the main account"; sends 1 "a private repository"

fresh; record 1 "$A"; record 2 "$A"; run
want 1 "no record for the merged head"; sends 1 "one miss"
has "$(cat "$T/sent")" "chief-thread Merge without a recorded approval: #2 in owner/repo" "one miss"
run; want 1 "second run still counts it"; sends 1 "second run repeats nothing"
has "$out" "1 without a recorded approval" "second run still counts it"
grep -qE 'merged:[0-9]{4}-[0-9]{2}-[0-9]{2}T' <<<"$(tail -n 1 "$T/listed")" || { FAIL=1; echo "FAIL: the second run does not list since a time" >&2; }

fresh; record 1 "$A"; record 2 "$B"; printf 'scripts/hooks/x.sh\t\n' >"$T/files"; run
want 1 "protected file without a judge line"; sends 2 "protected file without a judge line"
fresh; record 1 "$A" $'trust-reviewed=judge-1\n'; record 2 "$B" $'trust-reviewed=judge-1\n'; printf 'scripts/hooks/x.sh\t\n' >"$T/files"; run
want 0 "protected file with a judge line"
fresh; record 1 "$A"; record 2 "$B"; printf 'docs/a.md\tscripts/hooks/x.sh\n' >"$T/files"; run
want 1 "a rename out of a protected path"

fresh; record 1 "$A"; record 2 "$B"; : >"$T/files.fail"; run
want 2 "unreadable files"; has "$out" "not checked: #1" "unreadable files"
if grep -q '^cursor ' "$CP_STATE_DIR/unrecorded-merges.state" 2>/dev/null; then FAIL=1; echo "FAIL: unreadable files moved the cursor" >&2; fi

fresh; record 1 "$A"; : >"$T/send.fail"; run
want 2 "send fails"; has "$out" "not sent: #2" "send fails"
rm -f "$T/send.fail"; run; want 1 "sent on the next run"; sends 1 "sent on the next run"

fresh; record 1 "$A"; run --dry-run
want 1 "dry run"; sends 0 "dry run"
[ ! -e "$CP_STATE_DIR/unrecorded-merges.state" ] || { FAIL=1; echo "FAIL: a dry run wrote state" >&2; }

fresh; echo 'not json' >"$T/list.json"; run
want 2 "unreadable list"; has "$out" "NOT CHECKED" "unreadable list"

fresh; record 1 "$A" $'trust-reviewed=  \n'; record 2 "$B" $'trust-reviewed=judge-1\n'; printf 'scripts/hooks/x.sh\t\n' >"$T/files"; run
want 1 "a blank judge line"; sends 1 "a blank judge line"

fresh; record 1 "$A"; record 2 "$B"; echo 'cursor 2025-12-01T00:00:00Z' >"$CP_STATE_DIR/unrecorded-merges.state"; run --last 1
want 0 "a short --last"
grep -qxF 'cursor 2025-12-01T00:00:00Z' "$CP_STATE_DIR/unrecorded-merges.state" || { FAIL=1; echo "FAIL: a --last short of the backlog moved the cursor" >&2; }

fresh; printf '[%s]\n' "$(for i in 1 2 3 4; do printf '{"number":%s,"headRefOid":"%s","mergedAt":"2025-01-0%sT00:00:00Z","updatedAt":"2026-02-01T00:00:00Z","changedFiles":1},' "$i" "$A" "$i"; done | sed 's/,$//')" >"$T/list.json"; run --last 1
want 2 "old merges with fresh comments fill the list"; has "$out" "NOT CHECKED" "old merges with fresh comments fill the list"

state="$CP_STATE_DIR/unrecorded-merges.state"
fresh; record 1 "$A"; record 2 "$B"
cursor=$(jq -r '.[1].mergedAt' "$T/list.json")
since=$(jq -rn --arg c "$cursor" '$c | fromdate - 3600 | todate')
echo "cursor $cursor" >"$state"; run
want 0 "automatic overlap"
has "$(head -n 1 "$T/listed")" "merged:$since.." "the list starts an hour before the cursor"

fresh; record 1 "$A"; record 2 "$B"; echo "cursor $cursor" >"$state"; run --last 1
want 0 "--last inside the overlap"
grep -qxF "cursor $cursor" "$state" || { FAIL=1; echo "FAIL: a --last inside the overlap moved the cursor" >&2; }

fresh; record 1 "$A"; record 2 "$B"; echo "cursor $cursor" >"$state"; run --last 50
want 0 "--last covering all merges"
grep -qxF "cursor $cursor" "$state" || { FAIL=1; echo "FAIL: --last moved an existing cursor" >&2; }

fresh
anchor=$(jq -nr 'now | floor - 3*86400 - 1800') || exit 1
saved=$(jq -nr --argjson start "$anchor" '$start + 3600 | todate') || exit 1
echo "cursor $saved" >"$state"
jq -n --arg head "$A" --argjson start "$anchor" '
    [range(0;217) as $i | ($start + $i*1200 | todate) as $at |
    {number:($i+1), headRefOid:$head, mergedAt:$at, updatedAt:$at, changedFiles:1}]' >"$T/list.json" || exit 1
for ((i=1; i<=217; i++)); do record "$i" "$A" $'trust-reviewed=judge-1\n' || exit 1; done
run
want 0 "several days of merges"; sends 0 "several days of merges"
has "$out" "unrecorded-merges: 217 checked," "each merge checked once across inclusive boundaries"
[ "$(grep -c -- '--limit 1000 ' "$T/listed")" -eq 4 ] || { FAIL=1; echo "FAIL: expected four daily searches" >&2; }
[[ $(sed -n 's/^cursor //p' "$state") > $saved ]] || { FAIL=1; echo "FAIL: complete scan did not advance the cursor" >&2; }

fresh; echo "cursor $saved" >"$state"
jq -n --arg head "$A" --arg at "$saved" '[range(1;1001) |
    {number:., headRefOid:$head, mergedAt:$at, updatedAt:$at, changedFiles:1}]' >"$T/list.json" || exit 1
run
want 2 "full daily search"; has "$out" "NOT CHECKED" "full daily search"; sends 0 "full daily search"
has "$out" "1000" "daily limit"
grep -qxF "cursor $saved" "$state" || { FAIL=1; echo "FAIL: full search moved the cursor" >&2; }

fresh; echo 'cursor broken' >"$CP_STATE_DIR/unrecorded-merges.state"; run --last 2
want 2 "a broken cursor with --last"; sends 0 "a broken cursor sends nothing"

fresh; record 1 "$A"; record 2 "$B"; echo 'cursor 2999-01-01T00:00:00Z' >"$state"; run
want 2 "a saved time after now"; has "$out" "NOT CHECKED" "a saved time after now"; has "$out" "run --last <n> by hand" "a saved time after now"
grep -qxF 'cursor 2999-01-01T00:00:00Z' "$state" || { FAIL=1; echo "FAIL: the refusal changed the saved time" >&2; }
: >"$T/files.fail"; run --last 2; want 2 "--last with unreadable files after a saved time after now"
grep -qxF 'cursor 2999-01-01T00:00:00Z' "$state" || { FAIL=1; echo "FAIL: an incomplete --last changed the saved time" >&2; }
rm -f "$T/files.fail"; run --last 2; want 0 "--last after a saved time after now"
if ! grep -q '^cursor 2' "$state" || grep -q '^cursor 2999' "$state"; then FAIL=1; echo "FAIL: --last did not set the saved time right" >&2; fi
run; want 0 "the next run after --last"

fresh; run --last 251
want 2 "--last over the search limit"; has "$out" "at most 250" "--last over the search limit"

if ! command -v flock >/dev/null 2>&1 || ! command -v timeout >/dev/null 2>&1; then echo "SKIP: the lock case needs flock and timeout"; fi
if command -v flock >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1; then
    fresh; record 1 "$A"; record 2 "$B"
    exec 8>"$CP_STATE_DIR/unrecorded-merges.state.lock"; flock -n 8 || { FAIL=1; echo "FAIL: cannot take the lock" >&2; }
    out=$(timeout 5 bash "$T/tree/scripts/handover/unrecorded-merges.sh" 2>&1); rc=$?
    want 124 "a second run waits while one holds the lock"; sends 0 "a second run waits"
    exec 8>&-
fi

if [ "$FAIL" -eq 0 ]; then
    echo "PASS: 217 merges across four searches, existing cursor preserved on --last and a full search"
    echo "PASS: unrecorded-merges"
fi
exit "$FAIL"
