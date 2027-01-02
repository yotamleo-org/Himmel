#!/usr/bin/env bash
# Promise: a night run tells of each proof that newly fails once, and stays silent about the known ones.
# Layer: runs proofs-new.sh with a stand-in for gh that answers from files.
# Nearest test: test-proofs-join.sh writes the list this one reads.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
. scripts/lib/prim.sh || exit 1
scratch=$(tmpdir) || exit 1
trap 'rm -rf "$scratch"' EXIT

fail=0
ok() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1 (want '$3', got '$2')"; fail=1; fi; }
list() { local n; for n in "$@"; do printf 'scripts/evidence/drivers/himmel/%s.sh\tbroken\trc 1 detail of %s\n' "$n" "$n"; done; }

mkdir -p "$scratch/bin" "$scratch/runs/7"
cat > "$scratch/bin/gh" <<'STUB'
#!/usr/bin/env bash
filter=""; dest=""; body=""; title=""; args=("$@")
for ((i = 0; i < $#; i++)); do
    case "${args[$i]}" in
        --jq) filter=${args[$((i + 1))]} ;;
        -D) dest=${args[$((i + 1))]} ;;
        --body-file) body=${args[$((i + 1))]} ;;
        --title) title=${args[$((i + 1))]} ;;
    esac
done
case "$1 $2" in
    "api --paginate") [ ! -e "$S/down" ] || exit 1; jq -r "$filter" "$S/issues" ;;
    "run list") jq -r "$filter" "$S/runs.json" ;;
    "run download") [ -d "$S/runs/$3" ] && mkdir -p "$dest" && cp "$S/runs/$3/proofs-failing.tsv" "$dest/" ;;
    "label create") ;;
    "issue close") echo "close $3" >> "$S/did" ;;
    "issue create") echo "open $title" >> "$S/did"; cp "$body" "$S/body" ;;
    *) echo "unexpected: $*" >> "$S/did"; exit 1 ;;
esac
STUB
chmod +x "$scratch/bin/gh"

night() {
    list "$@" > "$scratch/failing.tsv"
    : > "$scratch/did"
    S="$scratch" PATH="$scratch/bin:$PATH" GITHUB_REPOSITORY=o/r GITHUB_RUN_ID=9 \
        bash scripts/evidence/proofs-new.sh "$scratch/failing.tsv" > "$scratch/out" 2>&1
    echo "$?:$(cat "$scratch/did")"
}

echo '[]' > "$scratch/issues"
echo '[{"databaseId":9},{"databaseId":8},{"databaseId":7}]' > "$scratch/runs.json"
list 101 102 > "$scratch/runs/7/proofs-failing.tsv"

ok "only known failures: nothing" "$(night 101 102)" "0:"
ok "a new failure: one issue with its name" "$(night 101 102 205)" "0:open Night proofs: 1 newly failing: 205"
ok "the issue shows the row of the new one only" "$(grep -o 'himmel/[0-9]*.sh' "$scratch/body")" "himmel/205.sh"
ok "the issue keeps the names for later nights" "$(grep -cFx '<!-- night-proofs: 205 -->' "$scratch/body")" 1
# shellcheck disable=SC2046 # one name each
ok "many new failures: ten names and a count" "$(night $(seq 301 312))" \
    "0:open Night proofs: 12 newly failing: 301, 302, 303, 304, 305, 306, 307, 308, 309, 310 and 2 more"

jq -n '[{number: 5, user: {login: "github-actions[bot]"}, body: "a proof said <!-- night-proofs: 900 -->\n<!-- night-proofs: 205 206 -->\n"},
    {number: 6, user: {login: "github-actions[bot]"}, body: "<!-- night-proofs: 207 -->"},
    {number: 3, user: {login: "github-actions[bot]"}, pull_request: {}, body: "<!-- night-proofs: 207 -->"},
    {number: 4, user: {login: "somebody"}, body: "<!-- night-proofs: 208 -->"}]' > "$scratch/issues"
ok "a proof an open issue names is not told again, an issue whose proofs hold is closed" "$(night 101 205)" "0:close 6"
ok "what a proof printed into an issue and a pull request count for nothing" "$(night 101 205 900)" "0:close 6
open Night proofs: 1 newly failing: 900"
ok "an issue of somebody else counts for nothing" "$(night 205 207 208)" "0:open Night proofs: 1 newly failing: 208"

touch "$scratch/down"
ok "GitHub gives no answer: an error, nothing opened or closed" "$(night 205 209)" "1:"
rm "$scratch/down"

echo '[]' > "$scratch/issues"
echo '[{"databaseId":9}]' > "$scratch/runs.json"
ok "no earlier list: nothing" "$(night 101 205)" "0:"
exit "$fail"
