#!/usr/bin/env bash
# Unit test for scripts/hooks/block-write-into-main-checkout.sh
# — the DESTINATION-based Bash/PowerShell write fence. Platform guard: any
# POSIX bash 3.2+ (see the guard's own header; both entry modes are already
# invoked BY a resolved bash).
#
# Exercises BOTH entry modes for every destination row via `check_both`:
#   - DIRECT-EXEC: `bash block-write-into-main-checkout.sh` with the raw JSON
#     hook payload on stdin — the shape the Claude Bash PreToolUse chain
#     actually uses (run-hook-with-bash.js's `spawnSync(bash, [member],
#     {input})`).
#   - SOURCED: `bash block-terminal-write-fence.sh` with the same payload —
#     the codex-lane adapter that sources this guard.
# A row that only exercised one mode would not prove the mode that actually
# ships proves anything — see FIXTURE RULE below for the other easy way to
# make this whole suite vacuous.
#
# FIXTURE RULE (load-bearing): fixtures are rooted under the REAL $HOME, NOT
# a bare `mktemp -d`. `/tmp` paths are exempted by is_temp_or_devnull, so
# every DENY row rooted under mktemp -d would silently pass as ALLOW for the
# wrong reason. Row 28 below is the FLIP CONTROL that proves this rule is
# load-bearing, not decorative.
# the fixture + harness setup (set, fixture repos, ok/bad/_run/
# check_*) moved to lib-test-write-fence.sh so this suite can be split into
# sibling shards (-heredoc, -matrix, -cd, -forms) under the CI per-suite cap.
# shellcheck disable=SC2154  # pass/fail are defined by the sourced lib
# shellcheck source=lib-test-write-fence.sh
. "$(dirname "$0")/lib-test-write-fence.sh"

_bwimc_worker_env() {
    export HIMMEL_CONSOLE_LEG=1 HIMMEL_HOLD_KEY=TEST-1 HIMMEL_HOLD_DOC="$FIX/home/worker-doc.md"
}
_bwimc_no_worker_env() {
    unset HIMMEL_CONSOLE_LEG HIMMEL_HOLD_KEY HIMMEL_HOLD_DOC
}
_bwimc_no_worker_env

echo "== DENY rows (destination-based, both wirings) =="

check_both "1 incident shape: cat > primary/scripts/hooks/x.sh (cwd=wt)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat > $FIX/primary/scripts/hooks/x.sh\",\"cwd\":\"$FIX/wt\"}}"

check_both "2 case-preserving: cat > Docs/Primary/... (cwd=wt)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat > $FIX/Docs/Primary/scripts/hooks/x.sh\",\"cwd\":\"$FIX/wt\"}}"

check_both "3 tee into primary" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"tee $FIX/primary/scripts/x.sh\",\"cwd\":\"$FIX/primary\"}}"

check_both "4 sed -i file operand into primary" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i 's/a/b/' $FIX/primary/scripts/x.sh\",\"cwd\":\"$FIX/primary\"}}"

check_both "5 sed -i -e program-internal > is not a target; file operand still denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i -e 's/>/x/' $FIX/primary/scripts/x.sh\",\"cwd\":\"$FIX/primary\"}}"

check_both "6 cp somefile primary/ (dest is an existing directory)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp somefile $FIX/primary/\",\"cwd\":\"$FIX/primary\"}}"

check_both "7 mv primary/scripts/x.sh wt/ (source inside primary denies)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv $FIX/primary/scripts/x.sh $FIX/wt/\",\"cwd\":\"$FIX/primary\"}}"

check_both "8 rm primary/scripts/x.sh" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm $FIX/primary/scripts/x.sh\",\"cwd\":\"$FIX/primary\"}}"

check_both "9 touch primary/.single-writer (creating the opt-out itself) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"touch $FIX/primary/.single-writer\",\"cwd\":\"$FIX/primary\"}}"

check_both "10 echo > primary/.single-writer (creating the opt-out itself) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x > $FIX/primary/.single-writer\",\"cwd\":\"$FIX/primary\"}}"

check_both "10b touch primary/scripts/.single-writer (not the repo root) still denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"touch $FIX/primary/scripts/.single-writer\",\"cwd\":\"$FIX/primary\"}}"

check_both "10c touch primary/.single-writer.bak (near-miss basename) still denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"touch $FIX/primary/.single-writer.bak\",\"cwd\":\"$FIX/primary\"}}"
check_both "10d echo > primary/.single-writerx (near-miss basename) still denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x > $FIX/primary/.single-writerx\",\"cwd\":\"$FIX/primary\"}}"

check_both "10e touch \$FIX/primary/.single-writer from cwd=wt (destination-based, not cwd-based) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"touch $FIX/primary/.single-writer\",\"cwd\":\"$FIX/wt\"}}"

_bwimc_worker_env
check_both_reason "10f worker: touch primary/.single-writer denies, says ask the chief" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"touch $FIX/primary/.single-writer\",\"cwd\":\"$FIX/wt\"}}" \
    "ask your chief"
check_both_reason "10g worker: echo > primary/.single-writer denies, says ask the chief" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x > $FIX/primary/.single-writer\",\"cwd\":\"$FIX/primary\"}}" \
    "ask your chief"
check_both "10h worker: rm primary/.single-writer (absent) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm -f $FIX/primary/.single-writer\",\"cwd\":\"$FIX/wt\"}}"
_w8725=$(_run_stderr "$DIRECT" "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"touch $FIX/primary/.single-writer\",\"cwd\":\"$FIX/wt\"}}")
case "$_w8725" in
    *'touch "'*) bad "10i worker: the deny recommends touching the marker — got: $(printf '%s' "$_w8725" | tr '\n' '|' | cut -c1-200)" ;;
    *) ok "10i worker: the deny does not recommend touching the marker" ;;
esac
export HIMMEL_HOLD_DOC=worker-doc.md
check_both "10j relative hold doc: touch primary/.single-writer allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"touch $FIX/primary/.single-writer\",\"cwd\":\"$FIX/wt\"}}"
_bwimc_worker_env
unset HIMMEL_HOLD_KEY
check_both "10k no hold key: touch primary/.single-writer allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"touch $FIX/primary/.single-writer\",\"cwd\":\"$FIX/wt\"}}"
_bwimc_worker_env
unset HIMMEL_CONSOLE_LEG
check_both "10l no HIMMEL_CONSOLE_LEG: touch primary/.single-writer allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"touch $FIX/primary/.single-writer\",\"cwd\":\"$FIX/wt\"}}"
_bwimc_no_worker_env

check_both "11 git commit cwd=primary (main) — both wirings agree" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git commit -m wip\",\"cwd\":\"$FIX/primary\"}}"

check_one "12a git commit cwd=featprimary (primary-feature) — direct-exec DENIES (new rule)" \
    "$DIRECT" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git commit -m wip\",\"cwd\":\"$FIX/featprimary\"}}"
check_one "12b git commit cwd=featprimary (primary-feature) — sourced/codex ALLOWS (unchanged, deliberate)" \
    "$FENCE" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git commit -m wip\",\"cwd\":\"$FIX/featprimary\"}}"

check_both "13 multi-sink: wt/ok.txt allows, primary/bad.txt still denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo a > $FIX/wt/ok.txt; echo b > $FIX/primary/bad.txt\",\"cwd\":\"$FIX/primary\"}}"

check_both "14 quoted redirect target (spaced filename) into primary" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x > \\\"$FIX/primary/quoted target.txt\\\"\",\"cwd\":\"$FIX/primary\"}}"

echo "== ALLOW rows =="

check_both "15 cat > wt/scripts/x.sh (linked worktree)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat > $FIX/wt/scripts/x.sh\",\"cwd\":\"$FIX/wt\"}}"

check_both "16 relative cat > scripts/x.sh — payload cwd (wt) wins over hook PWD (primary)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat > scripts/x.sh\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary"

check_both "17 printf '%s -> %s' — quoted arrow is not a redirect" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"printf '%s -> %s\\\\n' a b\",\"cwd\":\"$FIX/primary\"}}"

check_both "18 git log --format=\"%h -> %s\" — quoted arrow is not a redirect" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git log --format=\\\"%h -> %s\\\"\",\"cwd\":\"$FIX/primary\"}}"

HEREDOC_CMD=$(printf "python3 - <<'PY'\nif a > b:\n    pass\nPY")
HEREDOC_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$HEREDOC_CMD" | jq -Rs .),\"cwd\":\"$FIX/primary\"}}"
check_both "19 python3 heredoc body ('if a > b:') is blanked before the redirect scan" allow "$HEREDOC_JSON"

check_both "20 sed -i onto /tmp/f (is_temp_or_devnull exemption)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i 's/a/b/' /tmp/f\",\"cwd\":\"$FIX/primary\"}}"

check_both "21 echo > \"\$T/out\" — dynamic target fails open" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x > \\\"\$T/out\\\"\",\"cwd\":\"$FIX/primary\"}}"

check_both "22 echo > /dev/null 2>&1" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x > /dev/null 2>&1\",\"cwd\":\"$FIX/primary\"}}"

check_both "22b whitespace-only quoted-span candidate does not false-deny an ordinary command" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo \\\"a >\\\" \\\"target\\\"\",\"cwd\":\"$FIX/primary\"}}"

check_both "23 git commit cwd=wt (linked worktree)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git commit -m wip\",\"cwd\":\"$FIX/wt\"}}"

check_both "23b-i git -C swrepo commit (cwd=primary, -C target is single-writer) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git -C $FIX/swrepo commit -q -m x\",\"cwd\":\"$FIX/primary\"}}"

check_both "23b-ii git -C wt commit (cwd=primary, -C target is the worktree) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git -C $FIX/wt commit -m x\",\"cwd\":\"$FIX/primary\"}}"

check_both_reason "23b-iii git -C primary commit (cwd=wt, -C target is primary main) denies, names the -C target" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git -C $FIX/primary commit -m x\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary"

check_both "23b-iv git commit (cwd=primary, no -C) still denies (control)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git commit -m x\",\"cwd\":\"$FIX/primary\"}}"

check_both "23b-v git -C swrepo -C .. commit (chained relative -C lands outside any repo) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git -C $FIX/swrepo -C .. commit -m x\",\"cwd\":\"$FIX/primary\"}}"

check_both "23b-vi git --git-dir/--work-tree targeting swrepo allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git --git-dir=$FIX/swrepo/.git --work-tree=$FIX/swrepo commit -m x\",\"cwd\":\"$FIX/primary\"}}"

check_both_reason "23b-vii git -C \"\$(pwd)\" commit (unresolvable -C value) fails closed to cwd, notes the failure" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git -C \\\"\$(pwd)\\\" commit -m x\",\"cwd\":\"$FIX/primary\"}}" \
    "could not be resolved"

check_both_reason "23b-viii git --work-tree=wt --git-dir=primary/.git commit (both given) checks --git-dir's repo, not --work-tree's" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git --work-tree=$FIX/wt --git-dir=$FIX/primary/.git commit -m x\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary"

check_both "23b-ix git --git-dir=primary/.git -C \$FIX commit (relative --git-dir precedes -C) resolves against the FINAL -C dir, denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git --git-dir=primary/.git -C $FIX commit -m x\",\"cwd\":\"$FIX/swrepo\"}}"

check_both "23b-x git --work-tree=wt commit (cwd=primary, standalone --work-tree, no --git-dir/-C) still denies — HEAD moves in cwd's repo" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git --work-tree=$FIX/wt commit -m x\",\"cwd\":\"$FIX/primary\"}}"

check_both_reason "23b-xi git -C \"\$(pwd)\" commit (unresolvable -C, cwd=wt) fails CLOSED outright, not via cwd" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git -C \\\"\$(pwd)\\\" commit -m x\",\"cwd\":\"$FIX/wt\"}}" \
    "could not be resolved"

check_both "23b-xii git -C commit --git-dir=primary/.git commit (-C value is literally \"commit\", masks --git-dir from the scan) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git -C commit --git-dir=$FIX/primary/.git commit -m x\",\"cwd\":\"$FIX/wt\"}}"

check_both_reason "23b-xiii git --work-tree commit -C primary commit (--work-tree's operand is literally \"commit\", masks a later -C) denies, names the -C target" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git --work-tree commit -C $FIX/primary commit -q -m x\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary"

check_both "23b-xiv git --work-tree=commit --git-dir=primary/.git commit (compound --work-tree= form, --git-dir still resolves) denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git --work-tree=commit --git-dir=$FIX/primary/.git commit -q -m x\",\"cwd\":\"$FIX/wt\"}}"

check_both "23b-xv git --work-tree \$FIX/wt commit (cwd=wt, standalone --work-tree) still allows (control)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git --work-tree $FIX/wt commit -q -m x\",\"cwd\":\"$FIX/wt\"}}"

check_both "23b-xvi git -C wt --work-tree commit commit (-C already resolves to wt, --work-tree operand is \"commit\") still allows (control)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git -C $FIX/wt --work-tree commit commit -q -m x\",\"cwd\":\"$FIX/wt\"}}"

check_both "24 cat > primary/handovers/x.md (handovers carve-out)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat > $FIX/primary/handovers/x.md\",\"cwd\":\"$FIX/primary\"}}"

check_both "25 write into swrepo (.single-writer marker present)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x > $FIX/swrepo/x.txt\",\"cwd\":\"$FIX/swrepo\"}}"

check_one "26a git push origin main — direct-exec ALLOWS (not the external-write fence)" \
    "$DIRECT" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git push origin main\",\"cwd\":\"$FIX/primary\"}}"
check_one "26b git push origin main — sourced/codex still DENIES (class (a), unaffected)" \
    "$FENCE" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"git push origin main\",\"cwd\":\"$FIX/primary\"}}"

check_one "27 gh pr create --fill — direct-exec ALLOWS (not the external-write fence)" \
    "$DIRECT" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"gh pr create --fill\",\"cwd\":\"$FIX/primary\"}}"

check_both "28 FLIP CONTROL: incident shape retargeted at a /tmp-rooted primary -> allow (proves the no-tmp-fixture rule matters)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat > $TMPFIX/primary/scripts/hooks/x.sh\",\"cwd\":\"$FIX/wt\"}}"

mkrepo_committed "$FIX/tmp/primary" main
mkrepo_committed "$FIX/temp/primary" main
check_both "28b incident shape into a primary under a tmp-named dir (not a temp root) -> deny" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat > $FIX/tmp/primary/scripts/hooks/x.sh\",\"cwd\":\"$FIX/wt\"}}"
check_both "28c incident shape into a primary under a temp-named dir (not a temp root) -> deny" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat > $FIX/temp/primary/scripts/hooks/x.sh\",\"cwd\":\"$FIX/wt\"}}"
_systmp_root=$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null) || _systmp_root=/tmp  # swallow-ok: off macOS the key is unknown and /tmp is the system temp root
SYSTMP=$(mktemp -d "${_systmp_root%/}/himmel-bwimc-systmp.XXXXXX") || exit 1  # prim-ok: the control asserts the system temp root itself, so it must not be rooted elsewhere
trap 'rm -rf "$FIX" "$TMPFIX" "$SYSTMP"' EXIT
mkrepo_committed "$SYSTMP/primary" main
check_both "28d NEGATIVE CONTROL: incident shape into a primary under the system temp root -> allow" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat > $SYSTMP/primary/scripts/hooks/x.sh\",\"cwd\":\"$FIX/wt\"}}"

echo "== CR round 1 fixes (codex-2..6) =="

F2_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x > $FIX/primary/wording.txt\",\"cwd\":\"$FIX/primary\"}}"
F2_ERR=$(_run_stderr "$DIRECT" "$F2_JSON")
case "$F2_ERR" in
    *"its repo is on main/master"*) ok "29 direct-exec deny prints the 'on main/master' wording (codex-2)" ;;
    *) bad "29 direct-exec deny prints the 'on main/master' wording (codex-2) — got: [$F2_ERR]" ;;
esac
F2_ERR=$(_run_stderr "$FENCE" "$F2_JSON")
case "$F2_ERR" in
    *"its repo is on main/master"*) ok "29 sourced/codex deny prints the 'on main/master' wording (codex-2)" ;;
    *) bad "29 sourced/codex deny prints the 'on main/master' wording (codex-2) — got: [$F2_ERR]" ;;
esac

F3_CMD="echo 'text > \"$FIX/primary/q.txt\"'"
F3_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$F3_CMD" | jq -Rs .),\"cwd\":\"$FIX/primary\"}}"
check_both "30 quoted-argument '>' is not a real redirect (codex-3)" allow "$F3_JSON"

check_both "31 tee /dev/null primary/teed.txt — SECOND operand still denies (codex-4)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"tee /dev/null $FIX/primary/teed.txt\",\"cwd\":\"$FIX/primary\"}}"

check_both "32 sed -i -e's/a/b/' primary/existing.txt — attached -e still denies (codex-5)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i -e's/a/b/' $FIX/primary/existing.txt\",\"cwd\":\"$FIX/primary\"}}"

check_both "33a cp -t<primary> src (attached -t) denies (codex-6)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -t$FIX/primary src\",\"cwd\":\"$FIX/wt\"}}"
check_both "33b cp -t <primary> src (separated -t) denies (codex-6)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -t $FIX/primary src\",\"cwd\":\"$FIX/wt\"}}"
check_both "33c cp --target-directory=<primary> src denies (codex-6)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp --target-directory=$FIX/primary src\",\"cwd\":\"$FIX/wt\"}}"
check_both "33d mv -t<primary> src denies too (codex-6, same option on mv)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv -t$FIX/primary src\",\"cwd\":\"$FIX/wt\"}}"

echo "== CR round 3 fixes (codex-1/3/4) =="

check_both "34a echo x>primary/attached.txt (no space before >) denies (codex-1)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x>$FIX/primary/attached.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "34b echo x>>primary/attached2.txt (append, no space) denies (codex-1)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x>>$FIX/primary/attached2.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "34c control: echo x > primary/spaced.txt (already spaced) still denies (codex-1)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x > $FIX/primary/spaced.txt\",\"cwd\":\"$FIX/wt\"}}"

check_both "35 echo x 2>&1 (fd-dup) still allows after the attached-> fix (codex-1 regression guard)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x 2>&1\",\"cwd\":\"$FIX/wt\"}}"
check_both "35a both streams into the primary, a space before the name, denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >& $FIX/primary/stray.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "35b both streams into the primary, no space, denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >&$FIX/primary/stray.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "35c both streams into the primary, a stream number in front, denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x 1>&$FIX/primary/stray.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "35d both streams into a bare name in the primary denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >&stray.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "35e both streams into a name that starts with a digit denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >& 2stray.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "35f both streams into a quoted name in the primary denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >&'$FIX/primary/stray.txt'\",\"cwd\":\"$FIX/wt\"}}"
check_both "35o rm of a file in the primary behind a stream copy denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm 2>&1 $FIX/primary/stray.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "35p control: a write into the primary right after a stream copy still denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x 2>&1 >$FIX/primary/stray.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "35q a quoted name that starts like a stream number denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >&\\\"2)\\\"\",\"cwd\":\"$FIX/primary\"}}"
check_both "35r the same name in a bash -c body denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"bash -c 'echo x >&\\\"2)\\\"'\",\"cwd\":\"$FIX/primary\"}}"
check_both "35s control: zsh, touch in the primary behind a number pattern in the background still denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"print -r -- f<1-2>& touch $FIX/primary/stray.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "35t control: zsh, cd joined to the same pattern, then a write, still denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"print -r -- f<1-2>&cd $FIX/primary; echo x >stray.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "35g a stream copy with a space before the number allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >& 2\",\"cwd\":\"$FIX/primary\"}}"
check_both "35h a stream copy in a subshell allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"(echo x >&2)\",\"cwd\":\"$FIX/primary\"}}"
check_both "35i a closed stream allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x 2>&-; echo y 2>& -\",\"cwd\":\"$FIX/primary\"}}"
check_both "35ae a number with a dash behind it is a file name in zsh and denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x 2>&1-\",\"cwd\":\"$FIX/primary\"}}"
check_both "35af a number with a dash behind it allows in the worktree" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x 2>&1-\",\"cwd\":\"$FIX/wt\"}}"
check_both "35j a copy of the stream a variable names allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >&\$fd\",\"cwd\":\"$FIX/primary\"}}"
check_both "35k a quoted stream number allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >&'2'\",\"cwd\":\"$FIX/primary\"}}"
check_both "35u a stream number behind a backslash allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"printf x >&\\\\2\",\"cwd\":\"$FIX/primary\"}}"
check_both "35v a stream number with empty quotes behind it allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"printf x 2>&1\\\"\\\"\",\"cwd\":\"$FIX/primary\"}}"
check_both "35w a backslash inside quotes makes it a file name and denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >&\\\"\\\\2\\\"\",\"cwd\":\"$FIX/primary\"}}"
check_both "35x a quoted dash before a digit makes it a file name and denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >&\\\"2-\\\"3\",\"cwd\":\"$FIX/primary\"}}"
check_both "35l both streams into the worktree allow" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >& $FIX/wt/stray.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "35aa a number with a quoted dash behind it is a file name and denies" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >&2\\\"-\\\"\",\"cwd\":\"$FIX/primary\"}}"
check_both "35ab a number and a dash inside quotes are a file name and deny" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >&\\\"2-\\\"\",\"cwd\":\"$FIX/primary\"}}"
check_both "35ac a close with empty quotes behind it allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x 2>&-\\\"\\\"\",\"cwd\":\"$FIX/primary\"}}"
check_both "35ad a stream number in dollar quotes allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x 2>&\$'1'\",\"cwd\":\"$FIX/primary\"}}"
check_both "35y both streams into a worktree file named cd allow" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >& cd\",\"cwd\":\"$FIX/wt\"}}"
check_both "35z both streams into a file named cd in the primary deny" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >& cd\",\"cwd\":\"$FIX/primary\"}}"
check_both "35m both streams into a folder outside allow" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >&$FIX/outside-13412/a.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "35n rm in the worktree with a stream copy behind a space allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm >& 2 $FIX/wt/stray.txt\",\"cwd\":\"$FIX/primary\"}}"

check_both "36a echo hi > wt/link-to-primary.txt (symlink into primary) denies (codex-3)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo hi > $FIX/wt/link-to-primary.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "36b ARGUED REMOVAL: sed -i on that same symlink allows — sed -i replaces the worktree's own entry, referent untouched [twin: 36c]" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i 's/a/b/' $FIX/wt/link-to-primary.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both_reason "36c control: sed -i --follow-symlinks on that same symlink still denies (writes THROUGH)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i --follow-symlinks 's/a/b/' $FIX/wt/link-to-primary.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/wt/link-to-primary.txt"
check_both "36d control: sed -i on a symlink INSIDE the primary still denies (entry mode replaces the primary's own entry)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i 's/a/b/' $FIX/primary/link-to-wt.txt\",\"cwd\":\"$FIX/wt\"}}"

sedver=$(sed --version 2>/dev/null | grep -i 'GNU sed')  # gnu-ok: measures the HOST's own sed to pick which oracle rows below apply; SKIPs cleanly on non-GNU sed
if [ -n "$sedver" ]; then
    SEDGT="$FIX/sedground"
    mkdir -p "$SEDGT"

    printf 'orig\n' > "$SEDGT/referent-default.txt"
    ln -sf "$SEDGT/referent-default.txt" "$SEDGT/link-default.txt"
    sed -i 's/orig/changed/' "$SEDGT/link-default.txt" >/dev/null 2>&1  # gnu-ok: measures GNU sed -i's own default (ENTRY-replacing) semantics, the oracle 36b/36c/45e's mode choice rests on
    if [ "$(cat "$SEDGT/referent-default.txt" 2>/dev/null)" = "orig" ] && [ ! -L "$SEDGT/link-default.txt" ]; then
        ok "36e sed -i ground truth: default replaces the ENTRY (referent unchanged, entry no longer a symlink)"
    else
        bad "36e sed -i ground truth: default replaces the ENTRY — referent='$(cat "$SEDGT/referent-default.txt" 2>/dev/null)' still-symlink=$([ -L "$SEDGT/link-default.txt" ] && echo yes || echo no)"
    fi

    printf 'orig\n' > "$SEDGT/referent-follow.txt"
    ln -sf "$SEDGT/referent-follow.txt" "$SEDGT/link-follow.txt"
    sed -i --follow-symlinks 's/orig/changed/' "$SEDGT/link-follow.txt" >/dev/null 2>&1  # gnu-ok: measures GNU sed -i --follow-symlinks' own write-through semantics, the oracle's FOLLOW twin
    if [ "$(cat "$SEDGT/referent-follow.txt" 2>/dev/null)" = "changed" ] && [ -L "$SEDGT/link-follow.txt" ]; then
        ok "36f sed -i ground truth: --follow-symlinks writes THROUGH (referent changed, entry still a symlink)"
    else
        bad "36f sed -i ground truth: --follow-symlinks writes THROUGH — referent='$(cat "$SEDGT/referent-follow.txt" 2>/dev/null)' still-symlink=$([ -L "$SEDGT/link-follow.txt" ] && echo yes || echo no)"
    fi
else
    echo "  SKIP 36e/36f sed -i ground truth rows — host sed is not GNU sed ($(sed --version 2>&1 | head -1))"
fi

check_both "37 cp *.txt primary/ (glob source) still denies via the static destination (codex-4)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp *.txt $FIX/primary/\",\"cwd\":\"$FIX/wt\"}}"

echo "== CR round 4 fixes (codex-1/2/3) =="

check_both "38a cp -t primary *.txt (glob source, -t form) denies (codex-1)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -t $FIX/primary *.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "38b cp --target-directory=primary *.txt (glob source) denies (codex-1)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp --target-directory=$FIX/primary *.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "38c control: cp -t primary <static src> still denies (codex-1)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -t $FIX/primary src\",\"cwd\":\"$FIX/wt\"}}"

check_both "39a echo tee README.md (arg mentions tee, cwd=primary/main) allows (codex-2)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo tee README.md\",\"cwd\":\"$FIX/primary\"}}"
check_both "39b tee primary/teed2.txt (still the real command) denies (codex-2 regression guard)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"tee $FIX/primary/teed2.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "39c echo x | tee primary/piped.txt (piped tee starts its own clause) denies (codex-2 regression guard)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x | tee $FIX/primary/piped.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "39d sudo tee primary/sudoed.txt denies (codex-2 prefix-skip)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sudo tee $FIX/primary/sudoed.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "39e echo x | sudo tee primary/pipedsudo.txt denies (codex-2 prefix-skip)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x | sudo tee $FIX/primary/pipedsudo.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "39f FOO=1 tee primary/envpfx.txt denies (codex-2 prefix-skip, env assignment)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"FOO=1 tee $FIX/primary/envpfx.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "39g sudo -u someone tee primary/sudou.txt denies (codex-2 prefix-skip, sudo -u value)" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sudo -u someone tee $FIX/primary/sudou.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "39h command -v tee (query, no operand) still allows (codex-2 prefix-skip)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"command -v tee\",\"cwd\":\"$FIX/primary\"}}"

HS_CMD=$(printf 'cat <<<EOF\necho pwned > %s/hidden.txt' "$FIX/primary")
HS_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$HS_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both "40a cat <<<EOF then a real write on the next line denies (codex-3)" block "$HS_JSON"

HD_CMD=$(printf "cat <<EOF\necho not-a-write > %s/inbody2.txt\nEOF" "$FIX/primary")
HD_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$HD_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both "40b control: genuine unquoted heredoc <<EOF still blanks its body (codex-3)" allow "$HD_JSON"

echo "== operand/opener/splitter token classes + operation-chosen resolution =="

for _q in "single:echo '<<EOF'" "double:echo \"<<EOF\"" "comment:# <<EOF"; do
    _qname="${_q%%:*}"; _qline="${_q#*:}"
    _CMD=$(printf '%s\necho pwned > %s/q-%s.txt' "$_qline" "$FIX/primary" "$_qname")
    _JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
    check_both_reason "41 $_qname-quoted <<EOF does not blank the following real write" \
        "$_JSON" "its repo is on main/master"
done

HD5_CMD=$(printf "cat <<EOF\nit's not a write > %s/inbody3.txt\nEOF" "$FIX/primary")
HD5_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$HD5_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both "41d control: a genuine heredoc still blanks its body (quote state frozen inside it)" allow "$HD5_JSON"

check_both_reason "42a mv <primary>/tracked.txt \$DEST — static SOURCE checked despite a dynamic dest" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv $FIX/primary/existing.txt \$DEST\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/existing.txt"
check_both "42b control: cp <primary>/f \$DEST still allows (a cp SOURCE is READ-only)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp $FIX/primary/existing.txt \$DEST\",\"cwd\":\"$FIX/wt\"}}"

check_both_reason "43a tee /dev/null >|primary|/f (attached) denies via the redirect arm" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"tee /dev/null >$FIX/primary/t1.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/t1.txt"
check_both_reason "43b tee /dev/null >>|primary|/f (append, attached) denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"tee /dev/null >>$FIX/primary/t2.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/t2.txt"
check_both_reason "43c tee /dev/null > |primary|/f (spaced) denies naming the REAL path, not the bare '>'" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"tee /dev/null > $FIX/primary/t3.txt\",\"cwd\":\"$FIX/primary\"}}" \
    "target token: $FIX/primary/t3.txt"
check_both_reason "43d cp src >|primary|/f — arm (a) catches the redirect the cp arm no longer sees" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp $FIX/wt/z.txt >$FIX/primary/reloc.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/reloc.txt"
check_both_reason "43e rm >|wt|/log |primary|/f — the operand AFTER a redirect is still checked" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm >$FIX/wt/log $FIX/primary/existing.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/existing.txt"

check_both_reason "44a echo x >| |primary|/f (spaced clobber redirect) denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >| $FIX/primary/clob.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/clob.txt"
check_both_reason "44b echo x >||primary|/f (attached clobber redirect) denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >|$FIX/primary/clob2.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/clob2.txt"
check_both "44c control: a real pipe is still a clause boundary (echo x | tee wt/f)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x | tee $FIX/wt/piped.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "44d control: || is untouched by the >| rule" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"true || echo x > $FIX/wt/ored.txt\",\"cwd\":\"$FIX/wt\"}}"

check_both_reason "45a rm |primary|/link-to-wt.txt (entry INSIDE the primary) denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm $FIX/primary/link-to-wt.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/link-to-wt.txt"
check_both_reason "45b mv |primary|/link-to-wt.txt |wt|/x (mv SOURCE = entry) denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv $FIX/primary/link-to-wt.txt $FIX/wt/moved.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/link-to-wt.txt"
check_both "45c ARGUED REMOVAL: rm |wt|/link-to-primary.txt -> allow (rm never touches the referent) [mirror: 45a]" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm $FIX/wt/link-to-primary.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "45f ARGUED REMOVAL: mv |wt|/link-to-primary.txt |wt|/x -> allow (rename moves the entry) [mirror: 45b]" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv $FIX/wt/link-to-primary.txt $FIX/wt/moved2.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both_reason "45g mv |wt|/filelink |primary|/x denies on the DESTINATION (the source removal suppresses nothing)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv $FIX/wt/link-to-primary.txt $FIX/primary/x\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/x"
check_both_reason "45d control: a redirect THROUGH that same link still denies (FOLLOW)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo hi > $FIX/wt/link-to-primary.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "its repo is on main/master"
check_both "45e ARGUED REMOVAL: sed -i on that same link allows — sed -i replaces the worktree's own entry, referent untouched [twin: 45h]" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i 's/a/b/' $FIX/wt/link-to-primary.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both_reason "45h control: sed -i --follow-symlinks on that same link still denies (writes THROUGH)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i --follow-symlinks 's/a/b/' $FIX/wt/link-to-primary.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "its repo is on main/master"

check_both "46a tee /dev/null > /dev/null (cwd=primary) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"tee /dev/null > /dev/null\",\"cwd\":\"$FIX/primary\"}}"
check_both "46b tee /dev/null >/dev/null (attached, cwd=primary) allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"tee /dev/null >/dev/null\",\"cwd\":\"$FIX/primary\"}}"

check_both_reason "47a rm -r |wt|/dirlink/ (trailing slash forces FOLLOW) denies on the referent" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm -r $FIX/wt/dirlink/\",\"cwd\":\"$FIX/wt\"}}" \
    "resolved target: $FIX/primary/somedir"
check_both_reason "47b rm -r |wt|/dirlink/. (trailing /. forces FOLLOW) denies on the referent" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm -r $FIX/wt/dirlink/.\",\"cwd\":\"$FIX/wt\"}}" \
    "resolved target: $FIX/primary/somedir"
check_both "47c RATIFIED REMOVAL: rm -r |wt|/dirlink (bare final component) allows — ENTRY is worktree-local [mirror: 47f]" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm -r $FIX/wt/dirlink\",\"cwd\":\"$FIX/wt\"}}"
check_both_reason "47f MIRROR: rm -r |primary|/dirlink-out (entry INSIDE the primary) denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm -r $FIX/primary/dirlink-out\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/dirlink-out"
check_both_reason "47d mv |wt|/dirlink/ X denies (deliberate: real mv refuses this shape, we fail closed)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv $FIX/wt/dirlink/ $FIX/wt/x\",\"cwd\":\"$FIX/wt\"}}" \
    "resolved target: $FIX/primary/somedir"
check_both "47e PAIR CONTROL: mv |wt|/dirlink X (bare) allows — mv SOURCE is the ENTRY" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv $FIX/wt/dirlink $FIX/wt/x\",\"cwd\":\"$FIX/wt\"}}"

check_both_reason "48a rm |wt|/dirlink/* — the glob-free prefix follows into the primary" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm $FIX/wt/dirlink/*\",\"cwd\":\"$FIX/wt\"}}" \
    "resolved target: $FIX/primary/somedir"
check_both "48b NEW DENY, deliberate: rm *.txt with cwd inside a protected checkout denies on the cwd" block \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm *.txt\",\"cwd\":\"$FIX/primary\"}}"
check_both "48c FALSE-POSITIVE CONTROL: rm ./*.txt from the worktree still allows" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm ./*.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "48d FALSE-POSITIVE CONTROL: cp |primary|/*.txt |wt|/ allows — a cp SOURCE is a READ role" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp $FIX/primary/*.txt $FIX/wt/\",\"cwd\":\"$FIX/wt\"}}"

check_both_reason "49a ln -s x |primary|/newlink (creates an entry in the primary) denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -s $FIX/wt/z.txt $FIX/primary/newlink\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/newlink"
check_both_reason "49b ln (hard link) x |primary|/newhard denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln $FIX/wt/z.txt $FIX/primary/newhard\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/newhard"
check_both_reason "49c ln -t |primary| src denies (target-directory form)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -t $FIX/primary $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary"
check_both "49d FALSE-POSITIVE CONTROL: ln -s |primary|/a.txt |wt|/newlink allows (the TARGET is only read)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -s $FIX/primary/a.txt $FIX/wt/newlink\",\"cwd\":\"$FIX/wt\"}}"

echo "== CR round 1 (codex-1, codex-2) — both fail-OPENs in code THIS PR added =="

Q1_CMD=$(printf 'echo "\\"<<EOF"\necho pwned > %s/esc1.txt' "$FIX/primary")
Q1_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$Q1_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both_reason "50a echo \"\\\"<<EOF\" — an ESCAPED quote does not close the span (codex-1)" \
    "$Q1_JSON" "target token: $FIX/primary/esc1.txt"
Q2_CMD=$(printf "echo '<<EOF'\necho pwned > %s/esc2.txt" "$FIX/primary")
Q2_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$Q2_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both_reason "50b DISCRIMINATING CONTROL: plain quoted opener still denies (codex-1)" \
    "$Q2_JSON" "target token: $FIX/primary/esc2.txt"
Q3_CMD=$(printf 'echo "\\"hello"\necho pwned > %s/esc3.txt' "$FIX/primary")
Q3_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$Q3_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both_reason "50c DISCRIMINATING CONTROL: escaped quote with NO opener still denies (codex-1)" \
    "$Q3_JSON" "target token: $FIX/primary/esc3.txt"
P2A_CMD=$(printf '%s' "echo \"\\\";echo hi > $FIX/primary/p2a.txt\"")
P2A_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$P2A_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both "50d split_clauses: an escaped quote does not manufacture a clause (codex-1 pass 2)" allow "$P2A_JSON"
P2B_CMD=$(printf '%s' "echo \"a\\\"b\" ; echo pwned > $FIX/primary/p2b.txt")
P2B_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$P2B_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both_reason "50e split_clauses: a real write AFTER an escaped-quote argument still denies (codex-1 pass 2)" \
    "$P2B_JSON" "target token: $FIX/primary/p2b.txt"
P3_CMD=$(printf '%s' "echo \"a\\\" b\" > $FIX/primary/p3.txt")
P3_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$P3_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both_reason "50f tokenize: a real redirect after an escaped quote still denies (codex-1 pass 3)" \
    "$P3_JSON" "target token: $FIX/primary/p3.txt"
P4A_CMD=$(printf '%s' "echo \"\\\"\" > $FIX/primary/p4a.txt")
P4A_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$P4A_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both_reason "50g pre-spacing: a real redirect after an escaped quote still denies (codex-1 pass 4)" \
    "$P4A_JSON" "target token: $FIX/primary/p4a.txt"
P4B_CMD=$(printf '%s' "echo \"\\\">$FIX/primary/p4b.txt\"")
P4B_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$P4B_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both "50h pre-spacing: an arrow INSIDE the quoted span is still not a redirect (codex-1 pass 4)" allow "$P4B_JSON"

M5A_CMD=$(printf '%s\n%s' "echo 'x\\'" "echo pwned > $FIX/primary/p5a.txt")
M5A_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$M5A_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both_reason "50i MIRROR: a backslash inside SINGLE quotes is LITERAL — span closes (multi-line)" \
    "$M5A_JSON" "target token: $FIX/primary/p5a.txt"
M5B_CMD=$(printf '%s' "echo 'x\\' ; echo pwned > $FIX/primary/p5b.txt")
M5B_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$M5B_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both_reason "50j MIRROR: same, one line — the single-quote asymmetry is not a bug to 'fix'" \
    "$M5B_JSON" "target token: $FIX/primary/p5b.txt"

E1_CMD=$(printf '%s' "echo \\\"> $FIX/primary/esc-real.txt")
E1_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$E1_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both_reason "50k unquoted escape: echo \\\"> |primary|/f is a REAL redirect and denies" \
    "$E1_JSON" "target token: $FIX/primary/esc-real.txt"
E2_CMD=$(printf '%s' "echo x \\> $FIX/primary/esc-none.txt")
E2_JSON="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$E2_CMD" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
check_both "50l ARGUED REMOVAL: echo x \\> |primary|/f allows — an escaped > is not a redirect [pair: 50k]" allow \
    "$E2_JSON"

check_both_reason "51a ln -s src |wt|/dirlink (dest resolves to a PRIMARY dir) denies (codex-2)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -s $FIX/wt/z.txt $FIX/wt/dirlink\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both_reason "51b ln -t |wt|/dirlink src (target-directory through a link) denies (codex-2)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -t $FIX/wt/dirlink $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both "51c FALSE-POSITIVE CONTROL: ln -s src |wt|/wtdirlink (link to a WORKTREE dir) allows (codex-2)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -s $FIX/wt/z.txt $FIX/wt/wtdirlink\",\"cwd\":\"$FIX/wt\"}}"
check_both "51d FALSE-POSITIVE CONTROL: ln -s src |wt|/plainname (ordinary new entry) allows (codex-2)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -s $FIX/wt/z.txt $FIX/wt/plainname\",\"cwd\":\"$FIX/wt\"}}"

echo "== CR round 2 (codex-1, codex-2) — fail-OPENs in the round-1 fix =="

check_both_reason "52a tee /dev/null > /dev/null |primary|/f — operand AFTER a spaced redirect denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"tee /dev/null > /dev/null $FIX/primary/tee-after1.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/tee-after1.txt"
check_both_reason "52b tee /dev/null >/dev/null |primary|/f — operand AFTER an attached redirect denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"tee /dev/null >/dev/null $FIX/primary/tee-after2.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/tee-after2.txt"
check_both_reason "52c control: tee |primary|/f > /dev/null — operand BEFORE the redirect still denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"tee $FIX/primary/tee-before.txt > /dev/null\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/tee-before.txt"

check_both_reason "53a ln -sfn src |primary|/dirlink-out (bundled -n) denies — ENTRY replaced (codex-2)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -sfn $FIX/wt/z.txt $FIX/primary/dirlink-out\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/dirlink-out"
check_both_reason "53b ln -sfT src |primary|/dirlink-out (bundled -T) denies — ENTRY replaced (codex-2)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -sfT $FIX/wt/z.txt $FIX/primary/dirlink-out\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/dirlink-out"
check_both "53c DISCRIMINATING CONTROL: ln -sf src |primary|/dirlink-out (no -n) ALLOWS — writes through (codex-2)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -sf $FIX/wt/z.txt $FIX/primary/dirlink-out\",\"cwd\":\"$FIX/wt\"}}"
check_both_reason "53d ln -sft |primary|/somedir src — a -t value containing n/T is not a flag bundle" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -sft $FIX/primary/somedir $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/somedir"

check_both_reason "54a tee: operand after a redirect denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"tee /dev/null > /dev/null $FIX/primary/tw-tee.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/tw-tee.txt"
check_both_reason "54b rm: operand after a redirect denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm > /dev/null $FIX/primary/existing.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/existing.txt"
check_both_reason "54c touch: operand after a redirect denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"touch > /dev/null $FIX/primary/tw-touch.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/tw-touch.txt"
check_both_reason "54d cp: destination after a redirect denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp > /dev/null $FIX/wt/z.txt $FIX/primary/tw-cp.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/tw-cp.txt"
check_both_reason "54e mv: destination after a redirect denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv > /dev/null $FIX/wt/z.txt $FIX/primary/tw-mv.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/tw-mv.txt"
check_both_reason "54f sed -i: file operand after a redirect denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i s/a/b/ > /dev/null $FIX/primary/existing.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/existing.txt"
check_both_reason "54g ln: destination after a redirect denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -s > /dev/null $FIX/wt/z.txt $FIX/primary/tw-ln.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/tw-ln.txt"

check_both_reason "55a mv -T src |primary|/dirlink-out denies — destination is the ENTRY" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv -T $FIX/wt/z.txt $FIX/primary/dirlink-out\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/dirlink-out"
check_both_reason "55b mv --no-target-directory src |primary|/dirlink-out denies (long form)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv --no-target-directory $FIX/wt/z.txt $FIX/primary/dirlink-out\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/dirlink-out"
check_both_reason "55c mv -fT src |primary|/dirlink-out denies (BUNDLED short flags)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv -fT $FIX/wt/z.txt $FIX/primary/dirlink-out\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/dirlink-out"
check_both "55d CONTROL: mv src |primary|/dirlink-out (no -T) ALLOWS — writes THROUGH into the worktree" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv $FIX/wt/z.txt $FIX/primary/dirlink-out\",\"cwd\":\"$FIX/wt\"}}"
check_both "55e CONTROL: mv -n (that is --no-clobber, NOT --no-dereference) still ALLOWS" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv -n $FIX/wt/z.txt $FIX/primary/dirlink-out\",\"cwd\":\"$FIX/wt\"}}"
check_both "55f CONTROL: cp -T ALLOWS — real cp REFUSES this shape (rc=1) and writes nothing" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -T $FIX/wt/z.txt $FIX/primary/dirlink-out\",\"cwd\":\"$FIX/wt\"}}"
check_both "55g CONTROL: cp -rT (bundled) ALLOWS for the same reason" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -rT $FIX/wt/z.txt $FIX/primary/dirlink-out\",\"cwd\":\"$FIX/wt\"}}"
check_both "55h CONTROL: cp src |primary|/dirlink-out (no -T) ALLOWS — writes through" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp $FIX/wt/z.txt $FIX/primary/dirlink-out\",\"cwd\":\"$FIX/wt\"}}"
check_both_reason "55i rm -rf |primary|/somedir denies (bundled flags are flags, not operands)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm -rf $FIX/primary/somedir\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/somedir"
check_both_reason "55j cp -rt |primary|/somedir src denies (BUNDLED -t, previously missed)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -rt $FIX/primary/somedir $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/somedir"
check_both "55k CONTROL: cp -rt |wt|/realsub src still allows (bundled -t into a worktree dir)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -rt $FIX/wt/realsub $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}"

echo "== CR round 3 — destination resolution is verb AND type dependent =="

check_both_reason "56a mv src |primary|/link-to-wt.txt denies — rename REPLACES the link entry" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv $FIX/wt/z.txt $FIX/primary/link-to-wt.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/link-to-wt.txt"
check_both "56b DISCRIMINATING CONTROL: cp src |primary|/link-to-wt.txt ALLOWS — cp writes THROUGH into the worktree" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp $FIX/wt/z.txt $FIX/primary/link-to-wt.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "56c ARGUED REMOVAL: mv src |wt|/link-to-primary.txt ALLOWS — the entry is worktree-local [mirror: 56a]" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv $FIX/wt/z.txt $FIX/wt/link-to-primary.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both_reason "56d CONTROL: cp src |wt|/link-to-primary.txt still DENIES — cp writes THROUGH into the primary" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp $FIX/wt/z.txt $FIX/wt/link-to-primary.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "its repo is on main/master"
check_both_reason "56e CONTROL: mv src |primary|/newfile.txt (plain, non-existent dest) still denies" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv $FIX/wt/z.txt $FIX/primary/newfile.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/newfile.txt"
check_both_reason "56f CONTROL: mv src |primary|/ (destination IS a directory) still denies via FOLLOW" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv $FIX/wt/z.txt $FIX/primary/\",\"cwd\":\"$FIX/wt\"}}" \
    "its repo is on main/master"

check_both "57a ln -sf src |wt|/childdir ALLOWS — ln replaces the worktree-local child ENTRY (codex-3)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -sf $FIX/wt/z.txt $FIX/wt/childdir\",\"cwd\":\"$FIX/wt\"}}"
check_both "57b TWIN: mv src |wt|/childdir/ ALLOWS — rename replaces the child ENTRY too" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv $FIX/wt/z.txt $FIX/wt/childdir/\",\"cwd\":\"$FIX/wt\"}}"
check_both_reason "57c DISCRIMINATING CONTROL: cp src |wt|/childdir/ still DENIES — cp writes THROUGH the child" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp $FIX/wt/z.txt $FIX/wt/childdir/\",\"cwd\":\"$FIX/wt\"}}" \
    "its repo is on main/master"
check_both_reason "57d CONTROL: the DIRECTORY itself is still FOLLOW — ln -s src |wt|/dirlink denies (round-1 codex-2)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -s $FIX/wt/z.txt $FIX/wt/dirlink\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both "57e mv -t |wt|/childdir src ALLOWS — child ENTRY (the -t branch of the same rule)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv -t $FIX/wt/childdir $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "57f ln -t |wt|/childdir src ALLOWS — child ENTRY (the -t branch)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -t $FIX/wt/childdir $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both_reason "57g DISCRIMINATING CONTROL: cp -t |wt|/childdir src still DENIES — cp writes THROUGH" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -t $FIX/wt/childdir $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "its repo is on main/master"

echo "== round 5 (RETASK R-N1-SED-4b91d7) — long-option ABBREVIATIONS =="

check_both_reason "58a mv --no-target-dir src |primary|/dirlink-out denies (abbrev of --no-target-directory) [twin: 55b]" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv --no-target-dir $FIX/wt/z.txt $FIX/primary/dirlink-out\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/dirlink-out"
check_both_reason "58b ln -sf --no-derefer src |primary|/dirlink-out denies (abbrev of --no-dereference) [twin: 53a]" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -sf --no-derefer $FIX/wt/z.txt $FIX/primary/dirlink-out\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/dirlink-out"
check_both_reason "58c cp --target-dir |primary| src denies (abbrev of --target-directory) [twin: 33c]" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp --target-dir $FIX/primary $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary"
check_both_reason "58d cp --targ |primary| src denies (shorter abbrev, same prefix rule)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp --targ $FIX/primary $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary"
check_both_reason "58e sed -i --follow-sym on wt/link-to-primary.txt denies (abbrev of --follow-symlinks) [twin: 36c]" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i --follow-sym 's/a/b/' $FIX/wt/link-to-primary.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/wt/link-to-primary.txt"
check_both_reason "58f sed -i --follow on wt/link-to-primary.txt denies (shorter abbrev, same prefix rule)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i --follow 's/a/b/' $FIX/wt/link-to-primary.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/wt/link-to-primary.txt"
check_both "58g NEGATIVE CONTROL: mv --no-clobber src |primary|/dirlink-out still ALLOWS — unrelated long option, not --no-target-directory [mirror: 55e]" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv --no-clobber $FIX/wt/z.txt $FIX/primary/dirlink-out\",\"cwd\":\"$FIX/wt\"}}"
check_both "58h NEGATIVE CONTROL: sed -i --posix on wt/link-to-primary.txt still ALLOWS — unrelated long option, not --follow-symlinks" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i --posix 's/a/b/' $FIX/wt/link-to-primary.txt\",\"cwd\":\"$FIX/wt\"}}"

echo "== round 5 critic panel, codex-1 (RETASK R-N1-SED-4b91d7) — \`--\` end-of-options =="

check_both_reason "60a ln -s -- -n |wt|/dirlink denies (THE FINDING) — -n after -- is the ENTRY NAME, not a flag" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -s -- -n $FIX/wt/dirlink\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both "60b CONTROL (no --): ln -s -n |wt|/dirlink still ALLOWS — -n there IS a real flag (one-operand ln form)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -s -n $FIX/wt/dirlink\",\"cwd\":\"$FIX/wt\"}}"
check_both_reason "60c ln -s |wt|/z.txt -- |wt|/dirlink/l1 denies (-- then an ordinary child-entry operand)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -s $FIX/wt/z.txt -- $FIX/wt/dirlink/l1\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both_reason "60d cp -- |wt|/z.txt |wt|/dirlink/c1 denies (-- then ordinary operands, cp writes THROUGH)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -- $FIX/wt/z.txt $FIX/wt/dirlink/c1\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both_reason "60e CONTROL (no --): cp |wt|/z.txt |wt|/dirlink/c2 denies the same way" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp $FIX/wt/z.txt $FIX/wt/dirlink/c2\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both_reason "60f mv -- |wt|/z.txt |wt|/dirlink/m1 denies (-- then ordinary operands, mv REPLACES the child entry)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"mv -- $FIX/wt/z.txt $FIX/wt/dirlink/m1\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both_reason "60g rm -- |primary|/existing.txt denies (-- then an ordinary rm operand)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"rm -- $FIX/primary/existing.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "target token: $FIX/primary/existing.txt"
check_both_reason "60h touch -- |wt|/dirlink/tch1 denies (-- then an ordinary touch operand, FOLLOW mode)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"touch -- $FIX/wt/dirlink/tch1\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both_reason "60i printf x | tee -- |wt|/dirlink/t1 denies (-- inside tee's own operand collection)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"printf 'x\\\\n' | tee -- $FIX/wt/dirlink/t1\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both "60j sed -i -- 's/a/b/' |wt|/link-to-primary.txt ALLOWS (-- then the ordinary worktree-entry shape, 36b)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i -- 's/a/b/' $FIX/wt/link-to-primary.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both_reason "60k sed -i -- 's/a/b/' |primary|/link-to-wt.txt denies (-- then the ordinary primary-entry shape, 36d)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i -- 's/a/b/' $FIX/primary/link-to-wt.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/link-to-wt.txt"

echo "== round 6 panel, codex-1/codex-2 (RETASK R-N1-SED-4b91d7) — redirect sitting where a separated option VALUE is expected =="

check_both_reason "61a cp -t > /dev/null |primary|/somedir |wt|/z.txt denies (THE FINDING, plain >)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -t > /dev/null $FIX/primary/somedir $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both_reason "61b CONTROL (no redirect): cp -t |primary|/somedir |wt|/z.txt denies the same way" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -t $FIX/primary/somedir $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both_reason "61c ln -s -t > /dev/null |primary|/somedir |wt|/z.txt denies (same finding, ln)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"ln -s -t > /dev/null $FIX/primary/somedir $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both_reason "61d cp --target-directory > /dev/null |primary|/somedir |wt|/z.txt denies (long form, same TWANT path)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp --target-directory > /dev/null $FIX/primary/somedir $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both_reason "61e cp -t 2>/dev/null |primary|/somedir |wt|/z.txt denies (fd-numbered >, the accepted digit/operator split)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -t 2>/dev/null $FIX/primary/somedir $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both "61f NEGATIVE CONTROL: cp -t |wt| |wt|/z.txt still ALLOWS — -t names a worktree-local directory, nothing touches primary" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -t $FIX/wt $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both_reason "61g cp -t < /dev/null |primary|/somedir |wt|/z.txt denies (input redirect, spaced)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -t < /dev/null $FIX/primary/somedir $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both_reason "61h cp -t</dev/null |primary|/somedir |wt|/z.txt denies (input redirect, attached)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -t</dev/null $FIX/primary/somedir $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both_reason "61i cp -t 3</dev/null |primary|/somedir |wt|/z.txt denies (input redirect, fd-numbered)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -t 3</dev/null $FIX/primary/somedir $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both_reason "61j cp --targ > /dev/null |primary|/somedir |wt|/z.txt denies (abbreviation + redirect together)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp --targ > /dev/null $FIX/primary/somedir $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both_reason "61k cp -t > /dev/null |primary|/somedir -- |wt|/z.txt denies (redirect-skip AND -- together)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -t > /dev/null $FIX/primary/somedir -- $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"

echo "== round 8 panel, codex-1/codex-2 (RETASK R-N1-SED-4b91d7) — round 6 fixed one hole and opened two =="

check_both "62a cat < |primary|/existing.txt ALLOWS — an input redirect is a READ" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat < $FIX/primary/existing.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "62b CONTROL: cat < |wt|/z.txt still ALLOWS" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat < $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "62c wc -l < |primary|/existing.txt ALLOWS — a different command, same read shape" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"wc -l < $FIX/primary/existing.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "62d CONTROL: cat |primary|/existing.txt (no redirect) still ALLOWS" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat $FIX/primary/existing.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both_reason "62e REGRESSION GUARD: echo x > |primary|/f still DENIES — an output redirect is still a write" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x > $FIX/primary/f\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/f"

check_both_reason "62f cp -t 2 > /dev/null |wt|/z.txt denies — '2' is a REAL value (space-separated), not an fd artifact" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -t 2 > /dev/null $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both_reason "62g CONTROL (no redirect): cp -t 2 |wt|/z.txt denies the same way" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -t 2 $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"

check_both_reason "62h ROUND-6 REGRESSION GUARD: cp -t |primary|/somedir > /dev/null |wt|/z.txt still denies (dir value, then an unrelated redirect)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -t $FIX/primary/somedir > /dev/null $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"
check_both_reason "62i ROUND-6 REGRESSION GUARD: cp -t 2>/dev/null |primary|/somedir |wt|/z.txt still denies (genuinely GLUED fd-digit, still discarded)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cp -t 2>/dev/null $FIX/primary/somedir $FIX/wt/z.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/somedir"

echo "== round 9 codex-3 (RETASK R-N1-SED-4b91d7) — sed's ENTRY GATE was a substring match, not a token decision =="

check_both "63a sed -n '1,3p' on the -i-in-the-PATH file ALLOWS (the false positive, fixed)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -n '1,3p' $FIX/primary/test-ws5-invariants.sh\",\"cwd\":\"$FIX/wt\"}}"
check_both "63b CONTROL: sed -n '1,3p' on the plain-named file ALLOWS — proves 63a is about the FILENAME, not sed -n" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -n '1,3p' $FIX/primary/run-shell-tests.sh\",\"cwd\":\"$FIX/wt\"}}"
check_both "63c sed -e 's/a/b/' (read, no -i) on the -i-in-the-PATH file ALLOWS" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -e 's/a/b/' $FIX/primary/test-ws5-invariants.sh\",\"cwd\":\"$FIX/wt\"}}"
check_both_reason "63d sed -i on the -i-in-the-PATH file still DENIES (negative control: narrowing pinned both ways)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i 's/a/b/' $FIX/primary/test-ws5-invariants.sh\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/test-ws5-invariants.sh"
check_both_reason "63e sed -i.bak (attached suffix) still DENIES" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i.bak 's/a/b/' $FIX/primary/test-ws5-invariants.sh\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/test-ws5-invariants.sh"
check_both_reason "63f sed -ni (bundled short form, an i inside a bundle) still DENIES" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -ni 's/a/b/p' $FIX/primary/test-ws5-invariants.sh\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/test-ws5-invariants.sh"
check_both_reason "63g sed -nie (bundled, i then a backup-suffix char) still DENIES — ground-truthed: writes a '...e' backup, not a separate -e" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -nie 's/a/b/p' $FIX/primary/test-ws5-invariants.sh\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/test-ws5-invariants.sh"
check_both_reason "63h sed --in-place still DENIES" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed --in-place 's/a/b/' $FIX/primary/test-ws5-invariants.sh\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/test-ws5-invariants.sh"
check_both_reason "63i sed --in-place=.bak still DENIES" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed --in-place=.bak 's/a/b/' $FIX/primary/test-ws5-invariants.sh\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/test-ws5-invariants.sh"
check_both_reason "63j sed --in-pl (unambiguous abbreviation of --in-place) still DENIES" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed --in-pl 's/a/b/' $FIX/primary/test-ws5-invariants.sh\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/test-ws5-invariants.sh"

echo "== round 10 (RETASK R-N1-SED-4b91d7) — round 9 panel: our <> regression + a pre-existing sed bundle gap =="

check_both_reason "64a cat <>|primary|/new-rw.txt denies (THE FINDING — read/write redirect creates the file)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat <>$FIX/primary/new-rw.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/new-rw.txt"
check_both_reason "64b cat 3<>|primary|/new-rwN.txt denies (fd-numbered read/write, ground-truthed against real bash)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat 3<>$FIX/primary/new-rwN.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/new-rwN.txt"
check_both_reason "64c cat <> |primary|/new-rw-spaced.txt denies (space AFTER the <> operator, before its target — ground-truthed, still valid bash)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat <> $FIX/primary/new-rw-spaced.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/new-rw-spaced.txt"
check_both "64d CONTROL: cat < |primary|/existing.txt still ALLOWS — plain input redirect is still a READ (round 7's fix, must stay green)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat < $FIX/primary/existing.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "64e NEGATIVE CONTROL: cat <>|wt|/local.txt (worktree-local) still ALLOWS" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"cat <>$FIX/wt/local.txt\",\"cwd\":\"$FIX/wt\"}}"

check_both_reason "65a sed -i -nes/xxx/yyy/ |primary|/existing.txt denies (THE FINDING — attached -e inside a bundle)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i -nes/xxx/yyy/ $FIX/primary/existing.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/existing.txt"
check_both_reason "65b sed -i -ne s/xxx/yyy/p |primary|/existing.txt denies (SEPARATE -e value after a bundle, ground-truthed)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i -ne s/xxx/yyy/p $FIX/primary/existing.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/existing.txt"
check_both_reason "65c sed -i -nfscript.sed |primary|/existing.txt denies (attached -f inside a bundle)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i -nfscript.sed $FIX/primary/existing.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/existing.txt"
check_both_reason "65d sed -i -nf script.sed |primary|/existing.txt denies (SEPARATE -f value after a bundle)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i -nf script.sed $FIX/primary/existing.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/existing.txt"
check_both_reason "65e CONTROL: sed -i -e s/xxx/yyy/ |primary|/existing.txt still DENIES (standalone -e, must stay green)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i -e s/xxx/yyy/ $FIX/primary/existing.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/existing.txt"
check_both_reason "65f CONTROL: sed -i s/xxx/yyy/ |primary|/existing.txt still DENIES (plain -i, no -e/-f, must stay green)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"sed -i s/xxx/yyy/ $FIX/primary/existing.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/existing.txt"

echo "== round 10 codex-1 (RETASK R-N1-SED-4b91d7) — the <> glue must respect escape/quote state, not the raw previous character =="

check_both_reason "66a echo x \\<>|primary|/g.txt denies (THE FINDING — escaped < does not glue with the real > after it)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x \\\\<>$FIX/primary/g.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/g.txt"
check_both_reason "66b CONTROL: echo x <>|primary|/h.txt still DENIES — a genuine unescaped <> still glues and writes (round 9's rows must stay green)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x <>$FIX/primary/h.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/h.txt"
check_both_reason "66c CONTROL: echo x > |primary|/i.txt still DENIES — an ordinary output redirect, unrelated to the glue fix" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x > $FIX/primary/i.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/i.txt"
check_both "66d NEGATIVE CONTROL: echo x \\<>|wt|/local.txt (worktree-local) still ALLOWS" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x \\\\<>$FIX/wt/local.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "66e CONTROL: echo x \"<>\"|primary|/dq.txt ALLOWS — a DOUBLE-quoted <> is inert literal text, not a redirect" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x \\\"<>\\\"$FIX/primary/dq.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "66f CONTROL: echo x '<>'|primary|/sq.txt ALLOWS — a SINGLE-quoted <> is inert literal text, not a redirect" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x '<>'$FIX/primary/sq.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "66g CONTROL: echo x <\\\\>|primary|/escgt.txt ALLOWS — a real < then an escaped > is still a READ (target starts with a literal >)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x <\\\\>$FIX/primary/escgt.txt\",\"cwd\":\"$FIX/wt\"}}"

echo "== round 11 codex-1 — the REPEATED-operator glue must respect escape/quote state too =="

check_both_reason "67a echo \\>>|primary|/rg.txt denies (THE FINDING — an escaped > does not glue with the real > after it)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo \\\\>>$FIX/primary/rg.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/rg.txt"
check_both_reason "67b echo \\>>>|primary|/ri.txt denies (the escaped > is spaced off, leaving a REAL >> append)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo \\\\>>>$FIX/primary/ri.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/ri.txt"
check_both_reason "67c CONTROL: echo x >>|primary|/rj.txt still DENIES — a genuine >> append still glues as ONE operator" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x >>$FIX/primary/rj.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/rj.txt"
check_both_reason "67d CONTROL: echo x 2>|primary|/rk.txt still DENIES — an fd-numbered redirect stays glued to its digit" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x 2>$FIX/primary/rk.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/rk.txt"
check_both "67e NEGATIVE CONTROL: echo \\>>|wt|/rlocal.txt (worktree-local) still ALLOWS" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo \\\\>>$FIX/wt/rlocal.txt\",\"cwd\":\"$FIX/wt\"}}"

echo "== round 12 — ESCAPED WHITESPACE is not a word boundary (the root cause behind rounds 10-12) =="

check_both_reason "68a echo foo\\ 2>|primary|/m.txt denies (GATE PANEL FINDING — an escaped space does not end the fd-digit run)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo foo\\\\ 2>$FIX/primary/m.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/m.txt"
check_both_reason "68b echo foo\\ 2>>|primary|/n.txt denies (same shape, fd append)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo foo\\\\ 2>>$FIX/primary/n.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/n.txt"
check_both_reason "68c echo x\\ >|primary|/p.txt denies (THE AUDIT FINDING — a PLAIN > after an escaped space, no fd digit)" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x\\\\ >$FIX/primary/p.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/p.txt"
check_both_reason "68d CONTROL: echo foo 2>|primary|/o.txt still DENIES — a REAL space keeps the fd digit glued to its operator" \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo foo 2>$FIX/primary/o.txt\",\"cwd\":\"$FIX/wt\"}}" \
    "$FIX/primary/o.txt"
check_both "68e NEGATIVE CONTROL: echo x\\ >|wt|/plocal.txt (worktree-local) still ALLOWS" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x\\\\ >$FIX/wt/plocal.txt\",\"cwd\":\"$FIX/wt\"}}"

for _ewop in '>' '>>' '2>' '2>>' '<>'; do
    check_both "68f class: echo x\\ ${_ewop}|primary| denies (escaped whitespace, op=${_ewop})" block \
        "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x\\\\ ${_ewop}$FIX/primary/ew-$$-w.txt\",\"cwd\":\"$FIX/wt\"}}"
    check_both "68f class: echo x\\ ${_ewop}|wt| allows (escaped whitespace, op=${_ewop})" allow \
        "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x\\\\ ${_ewop}$FIX/wt/ew-$$-w.txt\",\"cwd\":\"$FIX/wt\"}}"
done
check_both "68f class: echo x\\ <<|primary| allows (heredoc OPENER never writes through this path — false-positive guard)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x\\\\ <<$FIX/primary/ew-heredoc.txt\",\"cwd\":\"$FIX/wt\"}}"
check_both "68f class: echo x\\ <<|wt| allows (heredoc opener, worktree twin)" allow \
    "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo x\\\\ <<$FIX/wt/ew-heredoc.txt\",\"cwd\":\"$FIX/wt\"}}"

echo "== (an in-command HOME assignment taints ~ and \$HOME) =="
_r4359() {
    check_both "4359 $1" "$2" \
        "{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$3" | jq -Rs .),\"cwd\":\"$FIX/wt\"}}"
}
_P4359="$FIX/primary"
for _h4359 in "HOME=$_P4359;" "export HOME=$_P4359;" "declare HOME=$_P4359;" \
        "declare -x HOME=$_P4359;" "typeset -x HOME=$_P4359;" "readonly HOME=$_P4359;" \
        "f() { local HOME=$_P4359;" "export \"HOME=$_P4359\";" "export H\\OME=$_P4359;"; do
    _e4359=""; case "$_h4359" in 'f()'*) _e4359="; }; f" ;; esac
    for _cd4359 in "cd $FIX/wt &&" "cd \"\$D\" &&"; do
        # shellcheck disable=SC2088,SC2016  # literal ~ / $HOME: the command text under test
        for _t4359 in '~/x' '$HOME/x' '"${HOME}"/x'; do
            _r4359 "$_cd4359 $_h4359 ls > $_t4359 denies" block "$_cd4359 $_h4359 ls > $_t4359$_e4359"
        done
        _r4359 "$_cd4359 $_h4359 cp a ~/x denies" block "$_cd4359 $_h4359 cp $FIX/wt/a ~/x$_e4359"
        _r4359 "$_cd4359 $_h4359 cd ~ then a relative write denies" block "$_cd4359 $_h4359 cd ~ && ls > x$_e4359"
        _r4359 "$_cd4359 $_h4359 cd \$HOME then a relative write denies" block "$_cd4359 $_h4359 cd \$HOME && touch x$_e4359"
        _r4359 "$_cd4359 $_h4359 bare cd then a relative write denies" block "$_cd4359 $_h4359 cd; rm -f x$_e4359"
    done
done
for _cd4359 in "cd $FIX/wt &&" "cd \"\$D\" &&"; do
    # shellcheck disable=SC2088,SC2016  # literal ~ / $HOME: the command text under test
    for _t4359 in '~/x' '$HOME/x'; do
        for _w4359 in "HOME=$_P4359 sh -c" "env HOME=$_P4359 sh -c" "env -i HOME=$_P4359 sh -c" \
                "env -u PATH HOME=$_P4359 PATH=/bin bash -c"; do
            _r4359 "$_cd4359 $_w4359 'ls > $_t4359' denies" block "$_cd4359 $_w4359 'ls > $_t4359'"
        done
        _r4359 "$_cd4359 HOME=$_P4359 ls > $_t4359 (prefix) denies" block "$_cd4359 HOME=$_P4359 ls > $_t4359"
    done
    _r4359 "$_cd4359 env HOME=$_P4359 sh -c 'cd ~ && ls > x' denies" block \
        "$_cd4359 env HOME=$_P4359 sh -c 'cd ~ && ls > x'"
done
# shellcheck disable=SC2088,SC2016  # literal ~ / $HOME / substitutions: the command text under test
for _s4359 in 'H$(true)OME' 'H`true`OME' 'HO$(:)ME' 'export H$(true)OME'; do
    for _t4359 in '~/x' '$HOME/x'; do
        _r4359 "$_s4359=primary; ls > $_t4359 denies" block "$_s4359=$_P4359; ls > $_t4359"
    done
done
_r4359 "HOME=/tmp/h; echo hi allows" allow "HOME=/tmp/h; echo hi"
_r4359 "HOME=/tmp/x cat ~/f allows" allow "HOME=/tmp/x cat ~/f"
_r4359 "export HOME=/tmp/h; ls /tmp > /tmp/out allows" allow "export HOME=/tmp/h; ls /tmp > /tmp/out"
_r4359 "HOME=primary; cat ~/f; ls \$HOME allows" allow "HOME=$_P4359; cat ~/f; ls \$HOME"
_r4359 "HOME=primary; ls > wt/out (absolute worktree) allows" allow "HOME=$_P4359; ls > $FIX/wt/out"
_r4359 "env HOME=primary sh -c 'cat ~/f' > /tmp/out allows" allow "env HOME=$_P4359 sh -c 'cat ~/f' > /tmp/out"
_r4359 "cd wt && export HOME=/tmp/h; ls > /tmp/out allows" allow "cd $FIX/wt && export HOME=/tmp/h; ls > /tmp/out"
_r4359 "MYHOME=primary; ls > ~/x (not HOME) allows" allow "MYHOME=$_P4359; ls > ~/x"
_r4359 "echo \$HOME=1 > ~/x (no assignment) allows" allow "echo \$HOME=1 > ~/x"
_r4359 "no assignment: ls > ~/x allows" allow "ls > ~/x"

_j11798() { jq -cn --arg c "$1" --arg d "$2" '{tool_name:"Bash",tool_input:{command:$c,cwd:$d}}'; }
check_both "11798 ctl bash -c 'TIMEFORMAT=%R time sleep 0' from primary keeps the base value check (a relative assignment value resolves into the primary)" block \
    "$(_j11798 "bash -c 'TIMEFORMAT=%R time sleep 0'" "$FIX/primary")"
check_both "11798 r3 bash -c 'source <primary>/git-x.sh' from primary allows (one clause, only safe bytes)" allow \
    "$(_j11798 "bash -c 'source $FIX/primary/scripts/lib/git-x.sh'" "$FIX/primary")"
check_both "11798 r3 bash -c '. <primary>/git-x.sh' from primary allows (one clause, only safe bytes)" allow \
    "$(_j11798 "bash -c '. $FIX/primary/scripts/lib/git-x.sh'" "$FIX/primary")"
check_both "11798 r3 bash -c 'source <primary>/git-x.sh && fn' from primary allows (a bare word names a function, no operand)" allow \
    "$(_j11798 "bash -c 'source $FIX/primary/scripts/lib/git-x.sh && fn_x'" "$FIX/primary")"
check_both "11798 r3 ctl bash -c 'source <primary>/git-x.sh && fn <primary>/f' denies (the word has an operand)" block \
    "$(_j11798 "bash -c 'source $FIX/primary/scripts/lib/git-x.sh && fn_x $FIX/primary/f'" "$FIX/primary")"
check_both "11798 r3 ctl bash -c 'source <primary>/git-x.sh && cp a <primary>/f' denies" block \
    "$(_j11798 "bash -c 'source $FIX/primary/scripts/lib/git-x.sh && cp a $FIX/primary/f'" "$FIX/primary")"
# shellcheck disable=SC2016
check_both "11798 r4 ctl bash -c 'for f in <primary>/README.md; do rm \$f; done' denies (a for list word is still a target)" block \
    "$(_j11798 'bash -c '\''for f in '"$FIX"'/primary/README.md; do rm $f; done'\''' "$FIX/primary")"
check_both "11798 r4 ctl bash -c 'for HOME in scripts; do cd; touch x; done' denies (an uppercase loop variable skips no list word)" block \
    "$(_j11798 "bash -c 'for HOME in scripts; do cd; touch x; done'" "$FIX/primary")"
check_both "11798 r4 ctl bash -c 'for TMPDIR in scripts; do mktemp x.XXXXXX; done' denies (an uppercase loop variable skips no list word)" block \
    "$(_j11798 "bash -c 'for TMPDIR in scripts; do mktemp x.XXXXXX; done'" "$FIX/primary")"
# shellcheck disable=SC2016
check_both "11798 r4 ctl bash -c nested 'for f in README.md; do for g in x; do echo x > \$f; done; done' denies (an inner for does not drop the list words)" block \
    "$(_j11798 'bash -c '\''for f in README.md; do for g in x; do echo x > $f; done; done'\''' "$FIX/primary")"
# shellcheck disable=SC2016
check_both "11798 r4 ctl bash -c sequential 'for f in README.md; do :; done; for g in x; do echo x > \$f; done' denies" block \
    "$(_j11798 'bash -c '\''for f in README.md; do :; done; for g in x; do echo x > $f; done'\''' "$FIX/primary")"
# shellcheck disable=SC2016
check_both "11798 r4 ctl bash -c 'for f in README.md; do printf -v h %s f; echo x > \${!h}; done' denies (an indirect expansion reaches the list word)" block \
    "$(_j11798 'bash -c '\''for f in README.md; do printf -v h %s f; echo x > ${!h}; done'\''' "$FIX/primary")"
# shellcheck disable=SC2016
check_both "11798 r4 ctl bash -c 'for f in README.md; do echo x > \$f; done' denies (a bare list word is checked once the loop variable is used)" block \
    "$(_j11798 'bash -c '\''for f in README.md; do echo x > $f; done'\''' "$FIX/primary")"
check_both "11798 r4 ctl bash -c 'source /nonexistent/git-x.sh <primary>/f' denies (a positional argument of the sourced file is still a target)" block \
    "$(_j11798 "bash -c 'source /nonexistent/git-x.sh $FIX/primary/f'" "$FIX/primary")"
check_both "11798 r4 ctl bash -c '. <primary>/git-x.sh <primary>/f' denies (the dot form too)" block \
    "$(_j11798 "bash -c '. $FIX/primary/scripts/lib/git-x.sh $FIX/primary/f'" "$FIX/primary")"
check_both "11798 r2 bash -c 'TIMEFORMAT=%R; for ...; do time sleep 0; done' from primary allows" allow \
    "$(_j11798 'bash -c '\''TIMEFORMAT=%R; for c in a b; do time sleep 0; done'\''' "$FIX/primary")"
check_both "11798 r2 ctl bash -c 'TIMEFORMAT=%R; for ...; do time cp a <primary>/f; done' denies" block \
    "$(_j11798 'bash -c '\''TIMEFORMAT=%R; for c in a b; do time cp a '"$FIX"'/primary/f; done'\''' "$FIX/primary")"
check_both "11798 r2 ctl bash -c 'TIMEFORMAT=%R; cp a <primary>/f' denies" block \
    "$(_j11798 'bash -c '\''TIMEFORMAT=%R; cp a '"$FIX"'/primary/f'\''' "$FIX/primary")"
mkdir -p "$FIX/scratch11798"
_sed11798="sed -i 's/a/b/' f1.sh"  # gnu-ok: command text under test, never run
check_both "11798 r8 cd scratch; in-place sed; grep (session cwd primary) allows" allow \
    "$(_j11798 "cd $FIX/scratch11798; $_sed11798 f2.sh; grep -c a f1.sh f2.sh" "$FIX/primary")"
check_both "11798 r8 ctl cd scratch; cd primary; in-place sed denies" block \
    "$(_j11798 "cd $FIX/scratch11798; cd $FIX/primary; $_sed11798" "$FIX/scratch11798")"
check_both "11798 ctl cd primary; in-place sed (session cwd wt) denies" block \
    "$(_j11798 "cd $FIX/primary; $_sed11798" "$FIX/wt")"
check_both "11798 ctl in-place sed from primary denies" block \
    "$(_j11798 "$_sed11798" "$FIX/primary")"
check_both "11798 ctl bash -c 'source x.sh; cp a primary/b' denies" block \
    "$(_j11798 "bash -c 'source x.sh; cp a $FIX/primary/b'" "$FIX/wt")"
check_both "11798 ctl bash -c 'FOO=1 cp a primary/b' denies" block \
    "$(_j11798 "bash -c 'FOO=1 cp a $FIX/primary/b'" "$FIX/wt")"
check_both "11798 ctl bash -c 'time cp a primary/b' denies" block \
    "$(_j11798 "bash -c 'time cp a $FIX/primary/b'" "$FIX/wt")"
check_both "11798 ctl bash -c 'FOO+=x test -e <primary>/git-b' from primary keeps the base value check" block \
    "$(_j11798 "bash -c 'FOO+=x test -e $FIX/primary/git-b'" "$FIX/primary")"
check_both "11798 ctl bash -c 'TIMEFORMAT+=%R time sleep 0' from primary keeps the base value check" block \
    "$(_j11798 "bash -c 'TIMEFORMAT+=%R time sleep 0'" "$FIX/primary")"
check_both "11798 r2 bash -c 'TIMEFORMAT=\"%R wall %U user %S sys\"; for ...; do time sleep 0; done' from primary allows (a quoted value is one word)" allow \
    "$(_j11798 'bash -c '\''TIMEFORMAT="%R wall %U user %S sys"; for c in a b; do time sleep 0; done'\''' "$FIX/primary")"
check_both "11798 r2 ctl bash -c 'TIMEFORMAT=\"%R wall\"; cp a <primary>/f' denies (a quote in the body skips no operand)" block \
    "$(_j11798 'bash -c '\''TIMEFORMAT="%R wall"; cp a '"$FIX"'/primary/f'\''' "$FIX/primary")"
# shellcheck disable=SC2016
check_both "11798 r2 ctl bash -c 'TIMEFORMAT=\"\$(cp a <primary>/f)\"; time sleep 0' denies (a substitution in the value runs)" block \
    "$(_j11798 'bash -c '\''TIMEFORMAT="$(cp a '"$FIX"'/primary/f)"; time sleep 0'\''' "$FIX/primary")"
check_both "11798 r2 ctl bash -c 'TIMEFORMAT=\`touch <primary>/f\`' denies (a backtick in the value runs)" block \
    "$(_j11798 'bash -c '\''TIMEFORMAT=`touch '"$FIX"'/primary/f`'\''' "$FIX/primary")"
# shellcheck disable=SC2016
check_both "11798 r2 ctl bash -c 'TIMEFORMAT=\"\${x:-\$(touch <primary>/f)}\"' denies (a default with a substitution runs)" block \
    "$(_j11798 'bash -c '\''TIMEFORMAT="${x:-$(touch '"$FIX"'/primary/f)}"'\''' "$FIX/primary")"
check_both "11798 r2 ctl bash -c 'sh -c \"cp a <primary>/f\"' denies (a quoted nested body is still read)" block \
    "$(_j11798 'bash -c '\''sh -c "cp a '"$FIX"'/primary/f"'\''' "$FIX/primary")"
# shellcheck disable=SC2016
check_both "11798 r2 ctl bash -c 'echo \"\$(cp a <primary>/f)\"; true' denies (a quoted substitution is still read)" block \
    "$(_j11798 'bash -c '\''echo "$(cp a '"$FIX"'/primary/f)"; true'\''' "$FIX/primary")"
check_both "11798 r3 ctl bash -c 'source \"<primary>/git-x.sh; cp a <primary>/f\"' denies (a quoted word hides no write)" block \
    "$(_j11798 'bash -c '\''source "'"$FIX"'/primary/scripts/lib/git-x.sh; cp a '"$FIX"'/primary/f"'\''' "$FIX/primary")"
check_both "11798 ctl bash -c 'T=\"x tee primary/git-f\"; T=x tee primary/git-f' (an equal quoted value elsewhere must not hide the write) denies" block \
    "$(_j11798 "bash -c 'T=\"x tee $FIX/primary/git-f\"; T=x tee $FIX/primary/git-f'" "$FIX/wt")"
check_both "11798 ctl bash -c 'touch \";T=\"a primary/f\"\"' (quotes split the body differently than the clauses) denies" block \
    "$(_j11798 "bash -c 'touch \";T=\"a $FIX/primary/f\"\"'" "$FIX/wt")"
check_both "11798 ctl bash -c 'GIT_WORK_TREE=<primary> GIT_DIR=<primary>/.git git reset --hard' from a worktree (a skipped assignment's value is still a path) denies" block \
    "$(_j11798 "bash -c 'GIT_WORK_TREE=$FIX/primary GIT_DIR=$FIX/primary/.git git reset --hard'" "$FIX/wt")"
check_both "11798 ctl eval 'GIT_WORK_TREE=<primary> GIT_DIR=<primary>/.git git reset --hard' from a worktree denies" block \
    "$(_j11798 "eval 'GIT_WORK_TREE=$FIX/primary GIT_DIR=$FIX/primary/.git git reset --hard'" "$FIX/wt")"
check_both "11798 ctl bash -c 'TMPDIR=<primary>/scripts mktemp' from a worktree denies" block \
    "$(_j11798 "bash -c 'TMPDIR=$FIX/primary/scripts mktemp'" "$FIX/wt")"
check_both "11798 ctl eval export GIT_WORK_TREE=<primary> GIT_DIR=<primary>/.git; git reset --hard from a worktree (export keeps its operands in the value check) denies" block \
    "$(_j11798 "eval export GIT_WORK_TREE=$FIX/primary GIT_DIR=$FIX/primary/.git; git reset --hard" "$FIX/wt")"
check_both "11798 ctl eval export TMPDIR=<primary>/scripts/git-t; mktemp from a worktree denies" block \
    "$(_j11798 "eval export TMPDIR=$FIX/primary/scripts/git-t; mktemp" "$FIX/wt")"
check_both "11798 ctl eval GIT_WORK_TREE=primary from the primary's parent (a relative assignment value is still checked) denies" block \
    "$(_j11798 "eval GIT_WORK_TREE=primary" "$FIX")"
check_both "11798 ctl eval time GIT_WORK_TREE=primary from the primary's parent denies" block \
    "$(_j11798 "eval time GIT_WORK_TREE=primary" "$FIX")"
check_both "11798 ctl eval GIT_WORK_TREE=primary; export GIT_WORK_TREE; git --git-dir=<worktree> checkout -f from the primary's parent denies" block \
    "$(_j11798 "eval GIT_WORK_TREE=primary; export GIT_WORK_TREE; git --git-dir=$FIX/primary/.git/worktrees/wt checkout -f" "$FIX")"
check_both "11798 ctl bash -c 'tar -xzf /outside/x.tgz' from the primary (the extract goes to the cwd) denies" block \
    "$(_j11798 "bash -c 'tar -xzf /outside/x.tgz'" "$FIX/primary")"
check_both "11798 ctl eval tar -xzf /outside/x.tgz from the primary denies" block \
    "$(_j11798 "eval tar -xzf /outside/x.tgz" "$FIX/primary")"
check_both "11798 ctl cd <primary>; bash -c 'cpio -id' from a worktree (the extract goes to the cwd) denies" block \
    "$(_j11798 "cd $FIX/primary; bash -c 'cpio -id'" "$FIX/wt")"
check_both "11798 ctl dash -c 'a+=/usr/bin/cp source <primary>/f' from a worktree (dash runs a+= as the command) denies" block \
    "$(_j11798 "dash -c 'a+=/usr/bin/cp source $FIX/primary/f'" "$FIX/wt")"
check_both "11798 ctl bash -c 'X=1 time Y=/usr/bin/cp echo <primary>/f' from a worktree (time runs the next word as the command) denies" block \
    "$(_j11798 "bash -c 'X=1 time Y=/usr/bin/cp echo $FIX/primary/f'" "$FIX/wt")"
check_both "11798 ctl bash -c 'touch \\;x' from primary (a backslash joins the separator to the word) denies" block \
    "$(_j11798 "bash -c 'touch \\;x'" "$FIX/primary")"
check_both "11798 ctl eval 'touch \\;x' from primary (a backslash joins the separator to the word) denies" block \
    "$(_j11798 "eval 'touch \\;x'" "$FIX/primary")"
check_both "11798 ctl bash -c 'touch{,victim}' from primary (a brace-expanded word is no literal command word) denies" block \
    "$(_j11798 "bash -c 'touch{,victim}'" "$FIX/primary")"
check_both "11798 ctl bash -c 'touch \";x\"' from primary (a quoted bare word is no command word) denies" block \
    "$(_j11798 "bash -c 'touch \";x\"'" "$FIX/primary")"
check_both "11798 ctl eval 'touch \";x\"' from primary (a quoted bare word is no command word) denies" block \
    "$(_j11798 "eval 'touch \";x\"'" "$FIX/primary")"
check_both "11798 ctl bash -c T=\"x cp a primary/git-f\" (outer-shell quotes, the body runs cp) denies" block \
    "$(_j11798 "bash -c T=\"x cp a $FIX/primary/git-f\"" "$FIX/wt")"
check_both "11798 ctl eval T=\"x cp a primary/git-f\" (outer-shell quotes, the body runs cp) denies" block \
    "$(_j11798 "eval T=\"x cp a $FIX/primary/git-f\"" "$FIX/wt")"
check_both "11798 ctl bash -c 'T=x; cp a primary/git-f' (an assignment skip never covers a later clause) denies" block \
    "$(_j11798 "bash -c 'T=x; cp a $FIX/primary/git-f'" "$FIX/wt")"
check_both "11798 ctl bash -c 'T=\"x y\"; cp a primary/git-f' (a quoted assignment skip never covers a later clause) denies" block \
    "$(_j11798 "bash -c 'T=\"x y\"; cp a $FIX/primary/git-f'" "$FIX/wt")"
check_both "11798 ctl bash -c 'x/y=1 sleep primary/git-b' (a path word with =, not an assignment) denies" block \
    "$(_j11798 "bash -c 'x/y=1 sleep $FIX/primary/git-b'" "$FIX/wt")"
check_both "11798 ctl bash -c 'cp a b' from primary denies" block \
    "$(_j11798 "bash -c 'cp a b'" "$FIX/primary")"
check_both "11798 ctl bash -c 'TIMEFORMAT=x; echo hi > primary/f' denies" block \
    "$(_j11798 "bash -c 'TIMEFORMAT=x; echo hi > $FIX/primary/f'" "$FIX/wt")"

echo "== 13979: the check and its helpers have a language =="
_LG_DIR="$FIX/lang-git"; _LG_LOG="$_LG_DIR/seen"; mkdir -p "$_LG_DIR"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "LC_ALL=${LC_ALL-unset} LANG=${LANG-unset}" >> "%s"\nexec "%s" "$@"\n' \
    "$_LG_LOG" "$(command -v git)" > "$_LG_DIR/git"
chmod +x "$_LG_DIR/git"
_lang_json() { jq -cn --arg c "$1" --arg d "$FIX/wt" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}'; }
_lang_seen() {
    local label="$1" want="$2" got
    rm -f "$_LG_LOG"
    _lang_json "echo x > $FIX/primary/f" \
        | env -u LC_ALL -u LANG ${3:+"$3"} PATH="$_LG_DIR:$PATH" bash "$DIRECT" >/dev/null 2>&1
    got=$(sort -u "$_LG_LOG" 2>/dev/null)
    if [ "$got" = "$want" ]; then ok "$label"; else bad "$label — expected [$want] got [$got]"; fi
}
_lang_seen "13979 no language set: the helper sees C" "LC_ALL=unset LANG=C"
_lang_seen "13979 control, LANG set: kept" "LC_ALL=unset LANG=en_US.UTF-8" LANG=en_US.UTF-8
_lang_seen "13979 control, only LC_ALL set: kept" "LC_ALL=en_US.UTF-8 LANG=unset" LC_ALL=en_US.UTF-8
_lang_seen "13979 LANG set but empty: the helper sees C" "LC_ALL=unset LANG=C" LANG=

_lang_row() {
    local rc
    _lang_json "$4" | env -u LC_ALL -u LANG ${5:+"$5"} bash "$3" >/dev/null 2>&1
    rc=$?
    if [ "$rc" = "$2" ]; then ok "$1"; else bad "$1 — expected rc $2 got $rc"; fi
}
_utf8=$(locale -a 2>/dev/null | grep -iE '\.utf-?8$' | head -n 1)
[ -n "$_utf8" ] || echo "  SKIP 13979 umlaut rows under a UTF-8 language: locale -a lists none"
for _e in "" LANG=C ${_utf8:+"LANG=$_utf8"}; do
    for _s in "$DIRECT" "$FENCE"; do
        _n="13979 control ${_e:-no language} ${_s##*/}"
        _lang_row "$_n: umlaut and space in the path denies" 2 "$_s" "echo x > \"$FIX/primary/über mir.txt\"" "$_e"
        _lang_row "$_n: umlauts in the command denies" 2 "$_s" "echo 'Grüße' > $FIX/primary/f" "$_e"
        _lang_row "$_n: harmless with umlauts allows" 0 "$_s" "echo 'Grüße über alles'" "$_e"
    done
done


echo "== an extract with no destination writes into the cwd =="
_n11888=0
for c in 'tar -xzf /outside/x.tgz' 'tar xf /outside/x.tar' 'tar --extract --file /outside/x.tar' \
    'bsdtar -xf /outside/x.tar' 'cat /outside/x.tgz | tar -xz' \
    'cpio -id' 'cpio -idmv < /outside/x.cpio' 'cpio -i -F /outside/x.cpio' 'cpio --extract' \
    'cat /outside/x.cpio | cpio -id' \
    'unzip /outside/x.zip' 'unzip -o -q /outside/x.zip' 'unzip -P pw /outside/x.zip' "bash -c 'unzip /outside/x.zip'"; do
    _n11888=$((_n11888+1))
    check_both "11888 d$_n11888 $c from the primary denies" block "$(_j11798 "$c" "$FIX/primary")"
    check_both "11888 w$_n11888 $c from a worktree allows" allow "$(_j11798 "$c" "$FIX/wt")"
    check_both "11888 s$_n11888 $c from a folder outside any repo allows" allow "$(_j11798 "$c" "$FIX")"
done
for c in 'tar -xzf /outside/x.tgz' 'cpio -id' 'unzip /outside/x.zip'; do
    check_both "11888 cd <primary> && $c from a worktree denies" block \
        "$(_j11798 "cd $FIX/primary && $c" "$FIX/wt")"
done
mkdir -p "$FIX/scratch11888"
for c in 'tar xzf a.tgz' 'unzip a.zip' 'cpio -id < a.cpio'; do
    check_both "11888 cd scratch && $c from the primary allows" allow \
        "$(_j11798 "cd $FIX/scratch11888 && $c" "$FIX/primary")"
done
check_both "11888 cd back to the primary before tar denies" block \
    "$(_j11798 "cd $FIX/scratch11888 && cd $FIX/primary && tar xzf a.tgz" "$FIX/primary")"
check_both "11888 relative write after tar in scratch from the primary denies" block \
    "$(_j11798 "cd $FIX/scratch11888 && tar xzf a.tgz && echo x > f" "$FIX/primary")"
for c in "tar -xzf /outside/x.tgz -C $FIX/wt" "cpio -id -D $FIX/wt" "unzip /outside/x.zip -d $FIX/wt" \
    'tar -tf /outside/x.tar' 'tar -xOf /outside/x.tar a' 'tar --to-stdout -xf /outside/x.tar' \
    'cpio -t' 'cpio -it < /outside/x.cpio' 'unzip -l /outside/x.zip' 'unzip -p /outside/x.zip a' 'unzip -v'; do
    check_both "11888 ctl $c from the primary allows" allow "$(_j11798 "$c" "$FIX/primary")"
done
for c in 'unzip /outside/x.zip -d .' 'unzip /outside/x.zip -d sub' 'cpio -id -D .'; do
    check_both "11888 $c from the primary denies" block "$(_j11798 "$c" "$FIX/primary")"
done
for c in "unzip /outside/x.zip -d $FIX/primary/sub" "cpio -id --directory=$FIX/primary"; do
    check_both "11888 $c from a worktree denies" block "$(_j11798 "$c" "$FIX/wt")"
done
for c in 'unzip a.zip -d sub' 'cpio -id -D sub'; do
    check_both "11888 cd scratch && $c from the primary allows" allow \
        "$(_j11798 "cd $FIX/scratch11888 && $c" "$FIX/primary")"
done
# shellcheck disable=SC2016
check_both '11888 unzip -d "$dir" from the primary allows' allow \
    "$(_j11798 'unzip /outside/x.zip -d "$dir"' "$FIX/primary")"

echo "== tar, cpio and unzip options are read as the programs read them =="
_n14369=0
for c in 'tar --extrac -f /outside/x.tar' 'tar --ge -f /outside/x.tar' 'cpio --extrac < /outside/x.cpio' \
    'tar -xf /outside/x.tar --exclude --to-stdout' 'tar -xf /outside/x.tar -- --to-stdout' \
    'cpio -id -- -t < /outside/x.cpio' 'unzip -l --l /outside/x.zip' \
    'unzip -Ocp936 /outside/x.zip' 'unzip -Icp936 /outside/x.zip' \
    'ionice -c3 unzip /outside/x.zip' 'taskset -c 0 cpio -id' 'chrt 1 unzip /outside/x.zip' \
    'find . | cpio -pd sub' "bash <<< 'cpio -id'" \
    'tar -xf /outside/x.tar --to-command=cat' 'tar -xf /outside/x.tar --to-com cat' \
    'tar -xf /outside/x.tar -- m -C /outside' 'tar -xf /outside/x.tar -- --direc=/outside' \
    'tar -xf /outside/x.tar -- --one-top-level=/outside/o' \
    'tar -xf /outside/x.tar --one-top-level=/outside/o --one-top-level' 'tar --exclude -- -xf /outside/x.tar' \
    'cpio -id -- -D /outside' 'cpio -id -- -o' 'cpio -id -- -p /outside' 'cpio --ex' 'unzip -l --v /outside/x.zip' \
    'tar --exclude-tag -- -xf /outside/x.tar' 'tar --index-file -- -xf /outside/x.tar' \
    'tar -xf /outside/x.tar --index-file --to-stdo' 'tar -xf /outside/x.tar --exclude-tag --one-top-level=/outside/o' \
    'unzip /outside/x.zip a --d /outside' 'cpio --passphrase -- -id' \
    'tar --transf -- -xf /outside/x.tar' 'tar --newer-m -- -xf /outside/x.tar' 'tar --cd -- -xf /outside/x.tar' \
    'tar --older -- -xf /outside/x.tar' 'tar --block- -- -xf /outside/x.tar' 'cpio -f -- -id' 'cpio --fo -- -id' \
    'tar --old -xf /outside/x.tar' 'tar --block- -xf /outside/x.tar' 'tar --inc -xf /outside/x.tar' 'cpio --b -id' \
    "unzip \"\${ZIP:-/outside/x.zip}\"" 'unzip /outside/a:-b.zip' "tar -xf /outside/x.tar \"\${M:-Overview}\"" \
    'cpio -f -o -id' 'tar -xf /outside/x.tar --mo --to-stdo' 'unzip /outside/x.zip a -l' \
    'cpio --rename-batch-file -- -id' 'cpio -f --owner -id' 'cpio -f -D /outside -id' \
    'cpio -f --message --dir=/outside -id' 'tar -xf /outside/x.tar -s/a/O/' \
    'tar -xf /outside/x.tar m --dir=/outside' 'tar -xf /outside/x.tar -T /outside/l --dir=/outside' \
    'tar -xf /outside/x.tar --add-file=m --dir=/outside' 'tar -xf /outside/x.tar -K m --dir=/outside' \
    'tar -xf /outside/x.tar --cd /outside' 'unzip --xl /outside/x.zip' 'unzip --el /outside/x.zip'; do
    _n14369=$((_n14369+1))
    check_both "14369 d$_n14369 $c from the primary denies" block "$(_j11798 "$c" "$FIX/primary")"
    check_both "14369 s$_n14369 $c from a folder outside any repo allows" allow "$(_j11798 "$c" "$FIX")"
done
for c in "find . | cpio -pdm $FIX/primary/sub" "cpio -o -O $FIX/primary/x.cpio" "cpio -oF $FIX/primary/x.cpio" \
    "cpio -o --file=$FIX/primary/x.cpio" "tar -xf /outside/x.tar --direc=$FIX/primary" \
    "tar -xf /outside/x.tar --one-top-level=$FIX/primary/sub" \
    "find . | cpio -pd $FIX/primary/sub --owner root" "find . | cpio -pd $FIX/primary/sub --format newc" \
    "unzip /outside/x.zip a -O -d $FIX/primary/sub" \
    "tar -xf /outside/x.tar a:-f -C $FIX/primary" "find . | cpio -pd $FIX/primary/x:-y" \
    "cpio -pd -D $FIX/wt \"$FIX/primary/sub\"" "tar -xf /outside/x.tar -C $FIX/wt --one-top-level=\"$FIX/primary/sub\"" \
    "tar -xf /outside/x.tar --cd $FIX/primary" "find . | cpio -pd $FIX/primary/sub --block-size 512" \
    "unzip /outside/x.zip a -qd $FIX/primary/sub" "tar -tf /outside/x.tar --index-file=$FIX/primary/x.lst" \
    "cpio -o -D $FIX/primary -O x.cpio" "unzip -o-qd $FIX/primary/sub /outside/x.zip"; do
    check_both "14369 $c from a worktree denies" block "$(_j11798 "$c" "$FIX/wt")"
done
for c in 'tar -xf /outside/x.tar --to-stdo' "tar -xf /outside/x.tar --one-top-level=$FIX/scratch11888/o" \
    'tar -tf /outside/x.tar -- -x' 'unzip --l -l /outside/x.zip' 'unzip -OCP936 -l /outside/x.zip' \
    'cpio -o -O /outside/x.cpio' "find . | cpio -pdm $FIX/wt/sub" "cpio -it -F $FIX/primary/x.cpio" \
    'tar -xOf /outside/x.tar --one-top-level=sub' 'unzip -o-qd /outside /outside/x.zip' \
    'tar --incremental -C /outside -xf /outside/x.tar' 'unzip /outside/x.zip a -P -d /outside' \
    'tar xf /outside/x.tar -C /outside' 'tar -xf /outside/x.tar -C /outside m'; do
    check_both "14369 ctl $c from the primary allows" allow "$(_j11798 "$c" "$FIX/primary")"
done
for c in "bash <<< 'cpio -t'" "bash <<< 'tar -tf /outside/x.tar'"; do
    check_both "14369 ctl $c from the primary allows" allow "$(_j11798 "$c" "$FIX/primary")"
done

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
