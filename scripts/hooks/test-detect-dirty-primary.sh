#!/usr/bin/env bash
# Smoke test for detect-dirty-primary.sh.
#
# Platform guard: any POSIX bash 3.2+.
#
# Hermetic: git fixtures built under the REAL home (a temp dir there, NOT
# under /tmp — the FIXTURE RULE this suite follows), a hermetic HOME set
# only after that fixture is captured, and HIMMEL_PRIMARY_BASELINE_DIR
# pointed at a fixture subdirectory so this suite never touches the
# operator's real ~/.claude. Baselines are built by actually invoking the
# sibling record-primary-baseline.sh, cross-validating the pair rather than
# hand-writing baseline files.
set -uo pipefail

HOOKS_DIR="$(cd "$(dirname "$0")" && pwd)"
RECORD="$HOOKS_DIR/record-primary-baseline.sh"
DETECT="$HOOKS_DIR/detect-dirty-primary.sh"
[ -f "$RECORD" ] || { echo "recorder not found: $RECORD" >&2; exit 1; }
[ -f "$DETECT" ] || { echo "detector not found: $DETECT" >&2; exit 1; }

command -v jq  >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }
command -v git >/dev/null 2>&1 || { echo "SKIP: git not on PATH"; exit 0; }

REAL_GIT="$(command -v git)"

# shellcheck source=lib-fixture-root.sh
. "$HOOKS_DIR/lib-fixture-root.sh"
_FROOT=$(fixture_root) || exit 1
FIX="$(mktemp -d "$_FROOT/.acme-2526-detfix-XXXXXX")" || exit 1
trap 'rm -rf "$FIX"' EXIT

MAIN="$FIX/main"
mkdir -p "$MAIN"
git init -q "$MAIN"
printf 'A\n' > "$MAIN/a.txt"
printf 'B\n' > "$MAIN/b.txt"
printf 'C\n' > "$MAIN/c.txt"
git -C "$MAIN" add a.txt b.txt c.txt
git -C "$MAIN" -c user.email=t@example.invalid -c user.name=t commit -q -m init
git -C "$MAIN" branch -q feat/x
WT="$FIX/wt"
git -C "$MAIN" worktree add -q "$WT" feat/x

FAKEBIN="$FIX/fakebin"
mkdir -p "$FAKEBIN"
cat > "$FAKEBIN/git" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
    if [ "\$a" = "status" ]; then
        exit 1
    fi
done
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$FAKEBIN/git"

export HOME="$FIX/home"
mkdir -p "$HOME"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$FIX/gitconfig"

BASE_DIR="$FIX/baseline"

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

# shellcheck disable=SC2034
RED_CONTROL_TMPDIR="$FIX"
# shellcheck source=../lib/red-control.sh
# shellcheck disable=SC1091
. "$HOOKS_DIR/../lib/red-control.sh"

MUTANTS="$FIX/mutant-tree/scripts/hooks"
mkdir -p "$MUTANTS/lib" "$FIX/mutant-tree/scripts/guardrails" "$FIX/mutant-tree/scripts/lib"
cp "$HOOKS_DIR/lib/hook-jq.sh" "$MUTANTS/lib/"
cp "$HOOKS_DIR/../guardrails/lib.sh" "$FIX/mutant-tree/scripts/guardrails/lib.sh"
cp "$HOOKS_DIR/../lib/prim.sh" "$FIX/mutant-tree/scripts/lib/prim.sh"

_mutate_line() {
    local src="$1" dst="$2" old="$3" new="$4" line found=0
    : > "$dst"
    while IFS= read -r line || [ -n "$line" ]; do
        if [ "$line" = "$old" ]; then
            printf '%s\n' "$new" >> "$dst"
            found=1
        else
            printf '%s\n' "$line" >> "$dst"
        fi
    done < "$src"
    [ "$found" -eq 1 ]
}

_get_line() {
    local f="$1" pat="$2" n
    n="$(grep -Fc -- "$pat" "$f" 2>/dev/null)"
    [ "$n" = "1" ] || return 1
    grep -F -- "$pat" "$f"
}

reset_main() {
    git -C "$MAIN" checkout -q -- .
    git -C "$MAIN" clean -qfd -- . >/dev/null 2>&1 || true
}

record_baseline() {
    printf '{"session_id":"%s"}' "$1" | \
        env CLAUDE_PROJECT_DIR="$2" HIMMEL_PRIMARY_BASELINE_DIR="$BASE_DIR" bash "$RECORD"
}

run_detect() {
    local sid="$1" proj="$2"; shift 2
    printf '{"session_id":"%s","tool_name":"Bash","tool_input":{"command":"true"}}' "$sid" | \
        env CLAUDE_PROJECT_DIR="$proj" HIMMEL_PRIMARY_BASELINE_DIR="$BASE_DIR" "$@" bash "$DETECT"
}

echo "== row (INCIDENT / UNGATED): baseline clean, a new tracked file is modified, HIMMEL_WORKER unset =="
reset_main
SID=sess-incident
record_baseline "$SID" "$MAIN" >/dev/null
printf 'A modified\n' > "$MAIN/a.txt"
unset HIMMEL_WORKER 2>/dev/null || true
out="$(run_detect "$SID" "$MAIN" env -u HIMMEL_WORKER 2>&1)"
rc=$?
if [ "$rc" -eq 2 ] && [[ "$out" == *a.txt* ]] && [[ "$out" == *"$MAIN"* ]]; then
    ok "incident shape (ungated, no HIMMEL_WORKER): exit 2, report names a.txt and the primary path"
else
    bad "incident shape: rc=$rc out=[$out]"
fi

echo "== row: reported ONCE — immediate second run with no further change =="
out2="$(run_detect "$SID" "$MAIN" 2>&1)"
rc2=$?
if [ "$rc2" -eq 0 ] && [ -z "$out2" ]; then
    ok "second run with no further change is silent (baseline rewritten after the report)"
else
    bad "second run: rc=$rc2 out=[$out2]"
fi

echo "== row: a SECOND, different new dirty file after the first report =="
printf 'B modified\n' > "$MAIN/b.txt"
out3="$(run_detect "$SID" "$MAIN" 2>&1)"
rc3=$?
if [ "$rc3" -eq 2 ] && [[ "$out3" == *b.txt* ]] && [[ "$out3" != *a.txt* ]]; then
    ok "second distinct dirty file: exit 2, names only b.txt (not the already-reported a.txt)"
else
    bad "second distinct dirty file: rc=$rc3 out=[$out3]"
fi
reset_main

echo "== row: a file already dirty at baseline time -> silent =="
SID=sess-alreadydirty
printf 'C already dirty at baseline\n' > "$MAIN/c.txt"
record_baseline "$SID" "$MAIN" >/dev/null
out4="$(run_detect "$SID" "$MAIN" 2>&1)"
rc4=$?
if [ "$rc4" -eq 0 ] && [ -z "$out4" ]; then
    ok "file already dirty when the session started is never reported"
else
    bad "already-dirty case: rc=$rc4 out=[$out4]"
fi
reset_main

echo "== row: no baseline file for the session -> exit 0 silent =="
SID=sess-nobaseline
out5="$(run_detect "$SID" "$MAIN" 2>&1)"
rc5=$?
if [ "$rc5" -eq 0 ] && [ -z "$out5" ]; then
    ok "no baseline file -> exit 0 silent (fail-open)"
else
    bad "no-baseline case: rc=$rc5 out=[$out5]"
fi

echo "== row: git status invocation failing -> exit 0, no verdict, once-per-session log marker =="
SID=sess-statusfail
record_baseline "$SID" "$MAIN" >/dev/null
out6="$(run_detect "$SID" "$MAIN" env PATH="$FAKEBIN:$PATH" 2>&1)"
rc6=$?
MARKER="$BASE_DIR/$SID.status-failed"
if [ "$rc6" -eq 0 ] && [ -z "$out6" ] && [ -f "$MARKER" ]; then
    ok "failed git status -> exit 0, no verdict, once-per-session marker written"
else
    bad "status-fail case: rc=$rc6 out=[$out6] marker_present=$([ -f "$MARKER" ] && echo yes || echo no)"
fi

echo "== row: dirty -> clean -> re-dirty on the SAME file is reported the SECOND time =="
reset_main
SID=sess-redirty
record_baseline "$SID" "$MAIN" >/dev/null
printf 'A first dirtying\n' > "$MAIN/a.txt"
out_r1="$(run_detect "$SID" "$MAIN" 2>&1)"
rc_r1=$?
if [ "$rc_r1" -eq 2 ] && [[ "$out_r1" == *a.txt* ]]; then
    ok "redirty: first dirtying reported (rc=2, names a.txt)"
else
    bad "redirty: first dirtying: rc=$rc_r1 out=[$out_r1]"
fi
git -C "$MAIN" checkout -q -- a.txt
out_r2="$(run_detect "$SID" "$MAIN" 2>&1)"
rc_r2=$?
if [ "$rc_r2" -eq 0 ] && [ -z "$out_r2" ]; then
    ok "redirty: reverting to clean is silent (nothing NEW vs. the dirty baseline)"
else
    bad "redirty: revert-to-clean run: rc=$rc_r2 out=[$out_r2]"
fi
printf 'A second dirtying\n' > "$MAIN/a.txt"
out_r3="$(run_detect "$SID" "$MAIN" 2>&1)"
rc_r3=$?
if [ "$rc_r3" -eq 2 ] && [[ "$out_r3" == *a.txt* ]]; then
    ok "redirty: re-dirtying the SAME file after a clean transition is reported AGAIN (rc=2) -- the old code left the baseline stale after the revert-to-clean run and silently missed this"
else
    bad "redirty: re-dirtying after clean transition: rc=$rc_r3 out=[$out_r3]"
fi
reset_main

echo "== row: run from a LINKED WORKTREE, dirt in the PRIMARY is still detected =="
reset_main
SID=sess-wt-detect
record_baseline "$SID" "$WT" >/dev/null
printf 'A dirtied via worktree-scoped session\n' > "$MAIN/a.txt"
out7="$(run_detect "$SID" "$WT" 2>&1)"
rc7=$?
if [ "$rc7" -eq 2 ] && [[ "$out7" == *a.txt* ]] && [[ "$out7" == *"$MAIN"* ]]; then
    ok "session scoped to a linked worktree still detects dirt in the PRIMARY"
else
    bad "linked-worktree case: rc=$rc7 out=[$out7]"
fi
reset_main

echo "== row (codex-8): comm must run under LC_ALL=C too, not the session locale =="
if ! locale -a 2>/dev/null | grep -qi '^en_US\.utf8$'; then
    echo "  SKIP comm-locale row: en_US.utf8 locale not installed on this station"
else
    reset_main
    SID=sess-comm-locale
    printf 'apple\n' > "$MAIN/apple.txt"
    printf 'zebra\n' > "$MAIN/Zebra.txt"
    git -C "$MAIN" add apple.txt Zebra.txt
    git -C "$MAIN" -c user.email=t@example.invalid -c user.name=t commit -q -m "add apple/Zebra fixtures"
    printf 'apple dirtied BEFORE baseline\n' > "$MAIN/apple.txt"
    record_baseline "$SID" "$MAIN" >/dev/null
    printf 'zebra dirtied AFTER baseline\n' > "$MAIN/Zebra.txt"
    out8="$(run_detect "$SID" "$MAIN" env LC_ALL=en_US.utf8 2>&1)"
    rc8=$?
    if [ "$rc8" -eq 2 ] && [[ "$out8" == *Zebra.txt* ]] && [[ "$out8" != *apple.txt* ]]; then
        ok "comm runs under LC_ALL=C: only the genuinely-new Zebra.txt is reported, apple.txt (already dirty at baseline) is not re-reported under a non-C session locale (codex-8)"
    else
        bad "comm-locale case (codex-8): rc=$rc8 out=[$out8] — expected rc=2 naming Zebra.txt but NOT apple.txt"
    fi
    reset_main
fi

echo "== row (codex-6 CR round 3): the rewrite temp file must be created INSIDE out_dir, not \${TMPDIR:-/tmp}, so the rename is same-filesystem =="
reset_main
SID=sess-tmp-locality
record_baseline "$SID" "$MAIN" >/dev/null
printf 'A dirtied for tmp-locality row\n' > "$MAIN/a.txt"
FAKEBIN3="$FIX/fakebin-mktemp"
mkdir -p "$FAKEBIN3"
MKTEMP_LOG="$FIX/mktemp-template.log"
rm -f "$MKTEMP_LOG"
REAL_MKTEMP="$(command -v mktemp)"
cat > "$FAKEBIN3/mktemp" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
    case "\$a" in
        -*) : ;;
        *) printf '%s\n' "\$a" >> "$MKTEMP_LOG" ;;
    esac
done
exec "$REAL_MKTEMP" "\$@"
EOF
chmod +x "$FAKEBIN3/mktemp"
run_detect "$SID" "$MAIN" env PATH="$FAKEBIN3:$PATH" >/dev/null 2>&1
tmpl="$(cat "$MKTEMP_LOG" 2>/dev/null)"
case "$tmpl" in
    "$BASE_DIR"/*) ok "temp file template is inside HIMMEL_PRIMARY_BASELINE_DIR — same filesystem as the rename target (codex-6)" ;;
    *) bad "temp file template NOT inside out_dir (codex-6): got [$tmpl] — expected a path under $BASE_DIR/" ;;
esac
reset_main

echo "== RED CONTROL 1 (reported-once): dropped baseline rewrite still re-reports on the next call =="
reset_main
SID=sess-ctrl-reported-once
record_baseline "$SID" "$MAIN" >/dev/null
printf 'A dirtied for control 1\n' > "$MAIN/a.txt"

# shellcheck disable=SC2016
old1="$(_get_line "$DETECT" 'atomic_write "$baseline_file"')"
if [ -z "$old1" ]; then
    bad "RED control 1 (reported-once) setup: exact target line not found in $DETECT — script drifted, control cannot run"
else
    mutant="$MUTANTS/detect-no-rewrite.sh"
    if ! _mutate_line "$DETECT" "$mutant" "$old1" "        true"; then
        bad "RED control 1 (reported-once) setup: mutation did not apply"
    else
        printf '{"session_id":"%s","tool_name":"Bash","tool_input":{"command":"true"}}' "$SID" | \
            env CLAUDE_PROJECT_DIR="$MAIN" HIMMEL_PRIMARY_BASELINE_DIR="$BASE_DIR" bash "$mutant" >/dev/null 2>&1

        probe="$MUTANTS/probe-reported-once.sh"
        cat > "$probe" <<PROBE
#!/usr/bin/env bash
out="\$(printf '{"session_id":"%s","tool_name":"Bash","tool_input":{"command":"true"}}' "$SID" | \\
    env CLAUDE_PROJECT_DIR="$MAIN" HIMMEL_PRIMARY_BASELINE_DIR="$BASE_DIR" bash "$mutant" 2>&1 >/dev/null)"
rc=\$?
names=""
for n in a.txt b.txt c.txt; do
    case "\$out" in
        *"\$n"*) names="\${names:+\$names,}\$n" ;;
    esac
done
[ -n "\$names" ] || names=none
printf 'rc=%s names=%s' "\$rc" "\$names"
PROBE
        chmod +x "$probe"

        red_control_run -- bash "$probe"
        if red_control_assert \
            --label "reported-once" \
            --observed     "$RED_CONTROL_OUT" \
            --expect-wrong "rc=2 names=a.txt" \
            --correct      "rc=0 names=none" \
            --note "WITHOUT the baseline rewrite after a report, a.txt is re-reported on every subsequent Bash call for the rest of the session instead of once"
        then pass=$((pass+1)); else fail=$((fail+1)); fi
    fi
fi
reset_main

echo "== RED CONTROL 2 (baseline-aware): ignoring the baseline re-reports an already-dirty file =="
reset_main
SID=sess-ctrl-baseline-aware
printf 'C already dirty at baseline (control 2)\n' > "$MAIN/c.txt"
record_baseline "$SID" "$MAIN" >/dev/null

old2="$(_get_line "$DETECT" 'baseline_out" | LC_ALL=C sort')"
if [ -z "$old2" ]; then
    bad "RED control 2 (baseline-aware) setup: exact target line not found in $DETECT — script drifted, control cannot run"
else
    new2="${old2/\$baseline_out/}"
    mutant="$MUTANTS/detect-ignore-baseline.sh"
    if ! _mutate_line "$DETECT" "$mutant" "$old2" "$new2"; then
        bad "RED control 2 (baseline-aware) setup: mutation did not apply"
    else
        probe="$MUTANTS/probe-baseline-aware.sh"
        cat > "$probe" <<PROBE
#!/usr/bin/env bash
out="\$(printf '{"session_id":"%s","tool_name":"Bash","tool_input":{"command":"true"}}' "$SID" | \\
    env CLAUDE_PROJECT_DIR="$MAIN" HIMMEL_PRIMARY_BASELINE_DIR="$BASE_DIR" bash "$mutant" 2>&1 >/dev/null)"
rc=\$?
names=""
for n in a.txt b.txt c.txt; do
    case "\$out" in
        *"\$n"*) names="\${names:+\$names,}\$n" ;;
    esac
done
[ -n "\$names" ] || names=none
printf 'rc=%s names=%s' "\$rc" "\$names"
PROBE
        chmod +x "$probe"

        red_control_run -- bash "$probe"
        if red_control_assert \
            --label "baseline-aware" \
            --observed     "$RED_CONTROL_OUT" \
            --expect-wrong "rc=2 names=c.txt" \
            --correct      "rc=0 names=none" \
            --note "WITHOUT baseline-awareness, c.txt (already dirty when the session started) is reported as if it were newly dirtied"
        then pass=$((pass+1)); else fail=$((fail+1)); fi
    fi
fi
reset_main

echo "== RED CONTROL 3 (status-failure never interpreted): a failed git status read as clean skips the once-per-session marker =="
SID=sess-ctrl-status-fail
record_baseline "$SID" "$MAIN" >/dev/null

# shellcheck disable=SC2016
old3="$(_get_line "$DETECT" 'if [ "$rc" -ne 0 ]; then')"
if [ -z "$old3" ]; then
    bad "RED control 3 (status-failure) setup: exact target line not found in $DETECT — script drifted, control cannot run"
else
    mutant="$MUTANTS/detect-status-fail-as-clean.sh"
    if ! _mutate_line "$DETECT" "$mutant" "$old3" 'if false; then'; then
        bad "RED control 3 (status-failure) setup: mutation did not apply"
    else
        marker="$BASE_DIR/$SID.status-failed"
        rm -f "$marker"
        probe="$MUTANTS/probe-status-fail.sh"
        cat > "$probe" <<PROBE
#!/usr/bin/env bash
out="\$(printf '{"session_id":"%s","tool_name":"Bash","tool_input":{"command":"true"}}' "$SID" | \\
    env CLAUDE_PROJECT_DIR="$MAIN" HIMMEL_PRIMARY_BASELINE_DIR="$BASE_DIR" PATH="$FAKEBIN:\$PATH" bash "$mutant" 2>&1 >/dev/null)"
rc=\$?
marker=absent; [ -f "$marker" ] && marker=present
printf 'rc=%s marker=%s stderr_empty=%s' "\$rc" "\$marker" "\$([ -z "\$out" ] && echo yes || echo no)"
PROBE
        chmod +x "$probe"

        red_control_run -- bash "$probe"
        if red_control_assert \
            --label "status-failure-never-interpreted" \
            --observed     "$RED_CONTROL_OUT" \
            --expect-wrong "rc=0 marker=absent stderr_empty=yes" \
            --correct      "rc=0 marker=present stderr_empty=yes" \
            --note "WITHOUT treating a failed git status as unverifiable, the once-per-session failure marker is never written -- a second failed call in the same session would re-attempt logging silently forever instead of exactly once"
        then pass=$((pass+1)); else fail=$((fail+1)); fi
    fi
fi
reset_main

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
