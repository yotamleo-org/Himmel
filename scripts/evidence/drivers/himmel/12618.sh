#!/usr/bin/env bash
# verify: feature
# evidence: check 26 re-runs a PR's driver through the anchor's record.sh and, in observe mode, logs a passing run, a would-fail control and an unreadable control as three separate ledger verdicts without failing the run.
# not-shown: the real sandboxed record.sh run, the ready-check wiring (test-ready-check-live.sh), and the UI, waiver and T2 steps
set -uo pipefail

ROOT="$PWD"
CHECK="$ROOT/scripts/verify/check26.sh"
fail() { echo "EVIDENCE-CLAIM fails: $*"; exit 1; }

if [ ! -f "$CHECK" ]; then
    echo "1. scripts/verify/check26.sh is absent at this ref"
    fail "no check26.sh"
fi

w="$(mktemp -d "${TMPDIR:?}/ev-12618.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

git init -q "$w/r" || fail "git init"
cd "$w/r" || fail "cd"
mkdir -p scripts/x
echo "echo run" > scripts/x/run.sh
git add -A
git commit -q -m base || fail "base commit"
base=$(git rev-parse HEAD)
git update-ref refs/remotes/origin/main "$base"
echo "echo changed" > scripts/x/run.sh
mkdir -p scripts/evidence/drivers/test
printf '#!/usr/bin/env bash\n# verify: fix\necho driver\n' > scripts/evidence/drivers/test/9001.sh
git add -A
git commit -q -m head || fail "head commit"
head=$(git rev-parse HEAD)
git diff --name-status -M "$base" "$head" > "$w/names"

mkdir -p "$w/a/scripts/evidence" "$w/a/scripts/verify"
cp "$ROOT/scripts/evidence/required.sh" "$w/a/scripts/evidence/required.sh"
cp "$ROOT/scripts/verify/paths.tsv" "$w/a/scripts/verify/paths.tsv"
printf 'observe\n' > "$w/a/scripts/verify/gate-mode"
cat > "$w/a/scripts/evidence/record.sh" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" != --print-header ] || exec bash "$REAL_RECORD" --print-header "$2"
side="" out=""
while [ $# -gt 0 ]; do
    case "$1" in --side) side="$2"; shift 2 ;; --out) out="$2"; shift 2 ;; *) shift ;; esac
done
scn=$(cat "$SCENARIO")
[ "$scn" != refuse ] || { echo "EVIDENCE-REFUSED timeout" >&2; exit 2; }
mkdir -p "$out"
echo scripts/x/run.sh > "$out/opened.txt"
echo '{}' > "$out/side.json"
case "$side" in
    before) echo "EVIDENCE-CLAIM fails: absent" > "$out/transcript.txt" ;;
    *) echo "EVIDENCE-CLAIM holds" > "$out/transcript.txt"; [ "$scn" != fail ] || exit 1 ;;
esac
exit 0
STUB
export REAL_RECORD="$ROOT/scripts/evidence/record.sh" SCENARIO="$w/scenario"

ledger="$w/r/.git/verify/check26.jsonl"
go() {
    echo "$1" > "$SCENARIO"
    bash "$CHECK" --pr 7 --head "$head" --base "$base" --title "fix(x): [TEST-9001] thing" --keys TEST-9001 \
        --names "$w/names" --anchor "$w/a" > "$w/out" 2>&1
    echo $? > "$w/rc"
}

go pass;   rc1=$(cat "$w/rc"); line1=$(cut -c1-9 "$w/out")
go fail;   rc2=$(cat "$w/rc"); line2=$(cut -c1-9 "$w/out")
go refuse; rc3=$(cat "$w/rc"); line3=$(cut -c1-9 "$w/out")

echo "2. passing run: exit $rc1, line $line1"
echo "3. would-fail control (After claim mismatch): exit $rc2, line $line2"
echo "4. unreadable control (record.sh refuses): exit $rc3, line $line3"
verdicts=$(jq -r .verdict "$ledger" | paste -sd' ' -)
echo "5. ledger verdicts: $verdicts"

bad=""
[ "$rc1$rc2$rc3" = 000 ] || bad="$bad exit-codes"
[ "$line1|$line2|$line3" = "[PASS] 26|[WARN] 26|[WARN] 26" ] || bad="$bad lines"
[ "$verdicts" = "pass would-fail unread" ] || bad="$bad verdicts"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
fail "$bad"
