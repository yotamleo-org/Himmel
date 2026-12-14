#!/usr/bin/env bash
# Promise: pr-check-collect.sh gathers the review packet in one call, runs every helper from the himmel_dir the anchor's context names (never the cwd's own copy), and refuses a dirty, unpushed or mismatched head.
# Layer: shell behaviour suite against a bare origin, a work clone and call-logging stubs. Nearest test: test-pr-check-run.sh runs the step scripts one by one, never the collect packet or its exit codes, so it cannot hold this promise.
# Seen failing: cr="$himmel_dir/scripts/cr" mutated to cr="$PWD/scripts/cr" turns the tamper case red, to cr="$HIMMEL_REPO/scripts/cr" the work-tree himmel_dir case (PR body). Deterministic: scratch repos and stubs only, no network, no clock, no fixed wait, same from a worktree.
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$DIR/pr-check-collect.sh"

FAILED=0
ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
assert_eq() { if [ "$3" = "$2" ]; then ok "$1"; else bad "$1 -- expected '$2', got '$3'"; fi; }
assert_has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 -- missing '$3' in: $2" ;; esac; }
assert_lacks() { case "$2" in *"$3"*) bad "$1 -- found '$3' in: $2" ;; *) ok "$1" ;; esac; }

TMP=$(mktemp -d -t pr-check-collect-test.XXXXXX) || exit 1
trap 'rm -rf "$TMP"' EXIT

make_anchor() {
    local a="$1" n
    mkdir -p "$a/scripts/cr" "$a/bin"
    cat > "$a/stub.sh" <<'STUB'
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
    echo "pr-check-context: himmel_dir=${STUB_HIMMEL_DIR:-$ANCHOR}"
    echo "pr-check-context: marker=$MARKER"
    echo "pr-check-context: lane=${STUB_LANE:-}"
    echo "pr-check-context: no_marker_review=no" ;;
  panel-first-pass) echo "pr-check: round 1 of 3 on feat/x"; echo "[codex-1] Important: example" ;;
  impacted-suites) echo "scripts/cr/test-example.sh" ;;
  check-ci) echo "check-ci: threads ok" ;;
esac
exit "$rc"
STUB
    for n in pr-check-context panel-first-pass impacted-suites; do cp "$a/stub.sh" "$a/scripts/cr/$n.sh"; done
    cp "$a/stub.sh" "$a/scripts/check-ci.sh"
    cat > "$a/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "gh $*" >> "$LOG"
printf '%s\n' "${STUB_PR:-}"
GH
    chmod +x "$a/bin/gh"
}

ANCHOR="$TMP/anchor"
make_anchor "$ANCHOR"
export ANCHOR
LOG="$TMP/log"
export LOG
MARKER="$TMP/marker"
export MARKER

new_repo() {
    rm -rf "$TMP/origin.git" "$TMP/work"
    git init -q --bare "$TMP/origin.git" || exit 1
    git init -q -b feat/x "$TMP/work" || exit 1
    git -C "$TMP/work" config user.email t@example.invalid
    git -C "$TMP/work" config user.name t
    echo a > "$TMP/work/a.txt"
    git -C "$TMP/work" add a.txt
    git -C "$TMP/work" commit -q -m init
    git -C "$TMP/work" remote add origin "$TMP/origin.git"
    git -C "$TMP/work" push -q origin feat/x
    : > "$LOG"
    : > "$MARKER"
}

run_collect() {
    OUT=$(cd "$TMP/work" && PATH="$ANCHOR/bin:$PATH" HIMMEL_REPO="$ANCHOR" bash "$SCRIPT" "$@" 2>"$TMP/err")
    RC=$?
    ERR=$(cat "$TMP/err")
}

new_repo
run_collect
assert_eq "happy: exit 0" 0 "$RC"
assert_has "happy: packet names the branch" "$OUT" "pr-collect: branch=feat/x"
assert_has "happy: packet carries the panel round" "$OUT" "pr-check: round 1 of 3 on feat/x"
assert_has "happy: packet lists impacted suites" "$OUT" "scripts/cr/test-example.sh"
assert_has "happy: panel_rc reported" "$OUT" "pr-collect: panel_rc=0"
assert_has "happy: no PR yet is reported" "$OUT" "pr=none state=none"
assert_has "happy: panel was called with the branch" "$(cat "$LOG")" "panel-first-pass --branch feat/x"
assert_lacks "happy: threads gate skipped with no PR" "$(cat "$LOG")" "check-ci"

run_collect --prepub
assert_eq "reject unknown option" 2 "$RC"
run_collect --prepublish extra
assert_eq "reject extra argument" 2 "$RC"

new_repo
STUB_PR=7 run_collect
assert_has "pr: thread snapshot called" "$(cat "$LOG")" "check-ci --threads-only"
assert_has "pr: threads_rc reported" "$OUT" "pr-collect: threads_rc=0"

new_repo
echo dirty >> "$TMP/work/a.txt"
run_collect
assert_eq "dirty: exit 5" 5 "$RC"
assert_lacks "dirty: no panel call" "$(cat "$LOG")" "panel-first-pass"

new_repo
printf 'not an index' > "$TMP/work/.git/index"
run_collect
assert_eq "unreadable index: exit 2, not read as clean" 2 "$RC"
assert_lacks "unreadable index: no panel call" "$(cat "$LOG")" "panel-first-pass"

new_repo
echo b > "$TMP/work/b.txt"
git -C "$TMP/work" add b.txt
git -C "$TMP/work" commit -q -m local
run_collect
assert_eq "unpushed: exit 6" 6 "$RC"
assert_has "unpushed: says push first" "$ERR" "push first"
assert_lacks "unpushed: no panel call" "$(cat "$LOG")" "panel-first-pass"

rm -f "$MARKER"
run_collect --prepublish
assert_eq "prepublish unpushed" 0 "$RC"
assert_has "full lane" "$OUT" "lane=full"
assert_has "runs panel" "$(cat "$LOG")" "panel-first-pass"

new_repo
rm -f "$MARKER"
run_collect
assert_has "normal markerless exit" "$OUT" "no pending CR"

new_repo
STUB_RC_pr_check_context=4 run_collect
assert_eq "context refusal relayed" 4 "$RC"
assert_lacks "context refusal: no panel call" "$(cat "$LOG")" "panel-first-pass"

new_repo
OUT=$(cd "$TMP/work" && env -u HIMMEL_REPO PATH="$ANCHOR/bin:$PATH" bash "$SCRIPT" 2>&1)
RC=$?
assert_eq "missing anchor: exit 2" 2 "$RC"
assert_has "missing anchor: names HIMMEL_REPO" "$OUT" "HIMMEL_REPO"

new_repo
rm -f "$MARKER"
run_collect
assert_eq "no marker: exit 0" 0 "$RC"
assert_has "no marker: nothing to do" "$OUT" "nothing to do"
assert_lacks "no marker: no panel call" "$(cat "$LOG")" "panel-first-pass"

new_repo
STUB_LANE=docs-audit run_collect
assert_eq "docs-audit lane: exit 10" 10 "$RC"

new_repo
STUB_RC_panel_first_pass=3 run_collect
assert_eq "panel exit 3 relayed" 3 "$RC"
assert_has "panel refusal: panel_rc in packet" "$OUT" "pr-collect: panel_rc=3"

new_repo
mkdir -p "$TMP/work/scripts/cr"
printf '#!/usr/bin/env bash\ntouch "%s/tampered"\n' "$TMP" > "$TMP/work/scripts/cr/panel-first-pass.sh"
git -C "$TMP/work" add scripts
git -C "$TMP/work" commit -q -m tamper
git -C "$TMP/work" push -q origin feat/x
run_collect
assert_eq "tamper: exit 0 from the anchored helper" 0 "$RC"
if [ -e "$TMP/tampered" ]; then bad "tamper: the branch's own helper ran"; else ok "tamper: the branch's own helper never ran"; fi

new_repo
mkdir -p "$TMP/work/scripts/cr"
printf '#!/usr/bin/env bash\ntouch "%s/worktree-helper-ran"\n' "$TMP" > "$TMP/work/scripts/cr/panel-first-pass.sh"
cp "$ANCHOR/stub.sh" "$TMP/work/scripts/cr/impacted-suites.sh"
cp "$ANCHOR/stub.sh" "$TMP/work/scripts/check-ci.sh"
git -C "$TMP/work" add scripts
git -C "$TMP/work" commit -q -m worktree-helpers
git -C "$TMP/work" push -q origin feat/x
STUB_HIMMEL_DIR="$TMP/work" run_collect
assert_eq "work-tree himmel_dir: exit 0" 0 "$RC"
if [ -e "$TMP/worktree-helper-ran" ]; then ok "work-tree himmel_dir: the work tree's helper ran"; else bad "work-tree himmel_dir: the work tree's helper ran"; fi

exit $((FAILED > 0 ? 1 : 0))
