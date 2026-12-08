#!/usr/bin/env bash
# Promise: pr-check-finish.sh records the model's verdict files, gates on orphans, blocking verdicts, impacted suites and threads, and clears the marker only through the anchored chokepoint, refusing a stale, dirty or unpushed head.
# Usage: bash scripts/cr/test-pr-check-finish.sh
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$DIR/pr-check-finish.sh"

FAILED=0
ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
assert_eq() { if [ "$3" = "$2" ]; then ok "$1"; else bad "$1 -- expected '$2', got '$3'"; fi; }
assert_has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- missing '$3' in: $2" ;; esac; }
assert_lacks() { case "$2" in *"$3"*) bad "$1 -- found '$3' in: $2" ;; *) ok "$1" ;; esac; }

TMP=$(mktemp -d -t pr-check-finish-test.XXXXXX) || exit 1
trap 'rm -rf "$TMP"' EXIT

ANCHOR="$TMP/anchor"
mkdir -p "$ANCHOR/scripts/cr" "$ANCHOR/bin"
cat > "$ANCHOR/stub.sh" <<'STUB'
#!/usr/bin/env bash
n=$(basename "$0" .sh)
echo "$n $*" >> "$LOG"
var="STUB_RC_$(printf '%s' "$n" | tr '-' '_')"
rc="${!var:-0}"
case "$n" in
  pr-check-context)
    if [ "$rc" -ne 0 ]; then echo "context refused" >&2; exit "$rc"; fi
    echo "pr-check-context: branch=feat/x"
    echo "pr-check-context: head=$(git rev-parse HEAD)"
    echo "pr-check-context: base=main"
    echo "pr-check-context: himmel_dir=$ANCHOR" ;;
  orphan-check) echo "orphan-check: ${STUB_ORPHANS:-0} unaddressed phase-A candidate(s)" ;;
  clear-review-marker) [ "$rc" -eq 0 ] && echo "CR clean - marker cleared" ;;
esac
exit "$rc"
STUB
for n in pr-check-context write-verdicts ledger-append orphan-check impacted-suites clear-review-marker review-round; do
    cp "$ANCHOR/stub.sh" "$ANCHOR/scripts/cr/$n.sh"
done
cp "$ANCHOR/stub.sh" "$ANCHOR/scripts/check-ci.sh"
cat > "$ANCHOR/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "gh $*" >> "$LOG"
printf '%s\n' "${STUB_PR:-}"
GH
chmod +x "$ANCHOR/bin/gh"
export ANCHOR
LOG="$TMP/log"
export LOG

new_repo() {
    rm -rf "$TMP/origin.git" "$TMP/work" "$TMP/in"
    git init -q --bare "$TMP/origin.git" || exit 1
    git init -q -b feat/x "$TMP/work" || exit 1
    git -C "$TMP/work" config user.email t@example.invalid
    git -C "$TMP/work" config user.name t
    echo a > "$TMP/work/a.txt"
    git -C "$TMP/work" add a.txt
    git -C "$TMP/work" commit -q -m init
    git -C "$TMP/work" remote add origin "$TMP/origin.git"
    git -C "$TMP/work" push -q origin feat/x
    HEAD_SHA=$(git -C "$TMP/work" rev-parse HEAD)
    mkdir -p "$TMP/in" "$TMP/work/.git/cr-aggregate-verdicts/feat"
    printf '@aggregate\nVERDICT [codex-1] = disproved\n' > "$TMP/in/verdicts"
    printf 'SUITE scripts/cr/test-example.sh = CI\n' > "$TMP/in/suites"
    printf 'VERDICT [codex-1] = disproved\n' > "$TMP/work/.git/cr-aggregate-verdicts/feat/x"
    : > "$LOG"
}

run_finish() {
    OUT=$(cd "$TMP/work" && PATH="$ANCHOR/bin:$PATH" HIMMEL_REPO="$ANCHOR" \
        bash "$SCRIPT" --head "${FIN_HEAD:-$HEAD_SHA}" --verdicts "$TMP/in/verdicts" --suites "$TMP/in/suites" "$@" 2>"$TMP/err")
    RC=$?
    CALLS=$(cat "$LOG")
}

new_repo
run_finish
assert_eq "happy: exit 0" 0 "$RC"
assert_has "happy: verdicts checked first" "$CALLS" "write-verdicts batch --branch feat/x --from-file $TMP/in/verdicts --check"
assert_has "happy: verdicts written" "$CALLS" "write-verdicts batch --branch feat/x --from-file $TMP/in/verdicts"
assert_has "happy: orphan check ran" "$CALLS" "orphan-check --branch feat/x"
assert_has "happy: suites recorded for the head" "$CALLS" "impacted-suites --check origin/main..$HEAD_SHA --from-file $TMP/in/suites --record --branch feat/x --head $HEAD_SHA"
assert_has "happy: chokepoint cleared the marker" "$CALLS" "clear-review-marker feat/x"
assert_has "happy: findings promoted" "$CALLS" "review-round promote --branch feat/x --head $HEAD_SHA"
assert_has "happy: no PR is reported, not silent" "$OUT" "no PR yet"
assert_has "happy: clear line relayed" "$OUT" "CR clean - marker cleared"

new_repo
printf 'op\n' > "$TMP/in/ops"
run_finish --ledger-ops "$TMP/in/ops"
assert_has "ops: ledger batch called" "$CALLS" "ledger-append batch --ops-file $TMP/in/ops"

new_repo
STUB_ORPHANS=2 run_finish
assert_eq "orphans: exit 21" 21 "$RC"
assert_lacks "orphans: marker not cleared" "$CALLS" "clear-review-marker"

new_repo
printf 'VERDICT [codex-1] = agreed\n' > "$TMP/work/.git/cr-aggregate-verdicts/feat/x"
run_finish
assert_eq "blocking verdict: exit 21" 21 "$RC"
assert_has "blocking verdict: counted" "$OUT" "blocking_verdicts=1"
assert_lacks "blocking verdict: marker not cleared" "$CALLS" "clear-review-marker"

new_repo
STUB_RC_impacted_suites=3 run_finish
assert_eq "impacted open: exit 21" 21 "$RC"
assert_lacks "impacted open: marker not cleared" "$CALLS" "clear-review-marker"

new_repo
STUB_PR=7 STUB_RC_check_ci=3 run_finish
assert_eq "unresolved threads: exit 21" 21 "$RC"
assert_has "unresolved threads: gate ran" "$CALLS" "check-ci --threads-only"
assert_lacks "unresolved threads: marker not cleared" "$CALLS" "clear-review-marker"

new_repo
STUB_RC_clear_review_marker=14 run_finish
assert_eq "chokepoint refusal 14 relayed" 14 "$RC"
assert_lacks "chokepoint refusal: no promote" "$CALLS" "review-round promote"

new_repo
STUB_RC_write_verdicts=1 run_finish
assert_eq "bad verdicts: exit 20" 20 "$RC"
assert_lacks "bad verdicts: no orphan check" "$CALLS" "orphan-check"
assert_lacks "bad verdicts: marker not cleared" "$CALLS" "clear-review-marker"

new_repo
run_finish --defer-to later-ticket
assert_has "defer: review-round defer called" "$CALLS" "review-round defer --head $HEAD_SHA --branch feat/x --defer-to later-ticket"
assert_lacks "defer: no direct clear" "$CALLS" "clear-review-marker"

new_repo
FIN_HEAD=0000000000000000000000000000000000000000 run_finish
assert_eq "stale head: exit 7" 7 "$RC"
assert_lacks "stale head: nothing written" "$CALLS" "write-verdicts"

new_repo
echo dirty >> "$TMP/work/a.txt"
run_finish
assert_eq "dirty: exit 5" 5 "$RC"

new_repo
echo b > "$TMP/work/b.txt"
git -C "$TMP/work" add b.txt
git -C "$TMP/work" commit -q -m local
FIN_HEAD=$(git -C "$TMP/work" rev-parse HEAD) run_finish
assert_eq "unpushed: exit 6" 6 "$RC"
assert_lacks "unpushed: nothing written" "$CALLS" "write-verdicts"

new_repo
OUT=$(cd "$TMP/work" && PATH="$ANCHOR/bin:$PATH" HIMMEL_REPO="$ANCHOR" bash "$SCRIPT" --head "$HEAD_SHA" --suites "$TMP/in/suites" 2>&1)
RC=$?
assert_eq "no verdicts file: exit 2" 2 "$RC"

new_repo
: > "$TMP/in/suites"
run_finish
assert_eq "empty suites file: exit 2" 2 "$RC"

new_repo
ln -s "$TMP/in/verdicts" "$TMP/in/link"
OUT=$(cd "$TMP/work" && PATH="$ANCHOR/bin:$PATH" HIMMEL_REPO="$ANCHOR" bash "$SCRIPT" --head "$HEAD_SHA" --verdicts "$TMP/in/link" --suites "$TMP/in/suites" 2>&1)
RC=$?
assert_eq "symlinked verdicts: exit 2" 2 "$RC"

new_repo
OUT=$(cd "$TMP/work" && env -u HIMMEL_REPO PATH="$ANCHOR/bin:$PATH" bash "$SCRIPT" --head "$HEAD_SHA" --verdicts "$TMP/in/verdicts" --suites "$TMP/in/suites" 2>&1)
RC=$?
assert_eq "missing anchor: exit 2" 2 "$RC"

new_repo
OUT=$(cd "$TMP/work" && PATH="$ANCHOR/bin:$PATH" HIMMEL_REPO="$ANCHOR" bash "$SCRIPT" --head abc --verdicts "$TMP/in/verdicts" --suites "$TMP/in/suites" 2>&1)
RC=$?
assert_eq "short head: exit 2" 2 "$RC"

new_repo
mkdir -p "$TMP/work/scripts/cr"
printf '#!/usr/bin/env bash\ntouch "%s/tampered"\n' "$TMP" > "$TMP/work/scripts/cr/clear-review-marker.sh"
git -C "$TMP/work" add scripts
git -C "$TMP/work" commit -q -m tamper
git -C "$TMP/work" push -q origin feat/x
FIN_HEAD=$(git -C "$TMP/work" rev-parse HEAD) run_finish
assert_eq "tamper: exit 0 from the anchored chokepoint" 0 "$RC"
if [ -e "$TMP/tampered" ]; then bad "tamper: the branch's own chokepoint ran"; else ok "tamper: the branch's own chokepoint never ran"; fi

exit $((FAILED > 0 ? 1 : 0))
