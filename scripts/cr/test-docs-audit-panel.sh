#!/usr/bin/env bash
# Smoke test for scripts/cr/docs-audit-panel.sh.
# Hermetic: the critic panel is a stub, so the paid panel is never invoked.
# rtk is hidden from the script under test unless a row puts the stub rtk on PATH.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT_SRC="$DIR/docs-audit-panel.sh"

fail=0
check() { [ "$1" = "$2" ] || { echo "FAIL: $3 - got '$1' want '$2'"; fail=1; }; }
contains() {
    case "$1" in
        *"$2"*) : ;;
        *) echo "FAIL: $3 - expected output to contain '$2', got: $1"; fail=1 ;;
    esac
}
not_contains() {
    case "$1" in
        *"$2"*) echo "FAIL: $3 - unexpectedly contains '$2'"; fail=1 ;;
        *) : ;;
    esac
}

tmp="$(mktemp -d -t docs-audit-panel-test.XXXXXX)"; trap 'rm -rf "$tmp"' EXIT

export HOME="$tmp/home"
export HIMMEL_POLICY_FOLLOWS_HOME=1
mkdir -p "$HOME/.himmel"
set_policy() {
    if [ -n "$1" ]; then printf '{"version":1,"policy":{"CR_REQUIRE_CROSS_MODEL":"%s"}}\n' "$1" > "$HOME/.himmel/config.json"
    else printf '{"version":1,"policy":{}}\n' > "$HOME/.himmel/config.json"; fi
}

root="$tmp/root"
mkdir -p "$root/scripts/cr" "$root/scripts/lib" "$root/scripts/guardrails"
cp "$SUT_SRC" "$root/scripts/cr/docs-audit-panel.sh"
cp "$DIR/anchor-handoff.sh" "$DIR/base-resolver.sh" "$root/scripts/cr/"
printf '#!/usr/bin/env bash\ncase "$*" in start*) echo 1 ;; *--unanswered*) exit 8 ;; abort*) echo "0 none" ;; esac\n' > "$root/scripts/cr/review-round.sh"
cp "$DIR/../lib/load-dotenv.sh" "$DIR/../lib/chokepoint-seam-guard.sh" "$root/scripts/lib/"
cp "$DIR/../guardrails/lib.sh" "$root/scripts/guardrails/lib.sh"
SUT="$root/scripts/cr/docs-audit-panel.sh"

STUB_MARKER="$tmp/stub-called"
STUB="$root/scripts/cr/critic-panel.sh"
cat > "$STUB" <<'STUBEOF'
#!/usr/bin/env bash
if [ -n "${STUB_STDIN:-}" ]; then cat > "$STUB_STDIN"; else cat >/dev/null; fi
[ -n "${STUB_MARKER:-}" ] && : > "$STUB_MARKER"
[ -n "${STUB_ARGS:-}" ] && printf '%s\n' "$*" > "$STUB_ARGS"
[ -n "${STUB_OUT:-}" ] && printf '%s\n' "$STUB_OUT"
[ -n "${STUB_ERR:-}" ] && printf '%s\n' "$STUB_ERR" >&2
exit "${STUB_RC:-0}"
STUBEOF
chmod +x "$STUB"
cp "$STUB" "$tmp/stub.orig"
export STUB_MARKER

repo="$tmp/repo"
mkdir -p "$repo"
(
    cd "$repo" || exit 1
    git init -q -b main .
    git config user.email t@t
    git config user.name t
    git config commit.gpgsign false
    echo base > f.txt
    git add f.txt
    git commit -q -m init
    git checkout -q -b feat
    echo change >> f.txt
    git commit -q -am change
)
head_feat="$(git -C "$repo" rev-parse feat)"
head_main="$(git -C "$repo" rev-parse main)"

hide_rtk() {
    local d m file out=""
    local -a dirs files
    IFS=: read -r -a dirs <<< "$1"
    for d in "${dirs[@]}"; do
        [ -n "$d" ] || continue
        if [[ ( -f "$d/rtk" && -x "$d/rtk" ) || ( -f "$d/rtk.exe" && -x "$d/rtk.exe" ) ]]; then
            m="$(mktemp -d "$tmp/no-rtk.XXXXXX")" || return 1
            d="$(CDPATH='' cd -- "$d" >/dev/null && pwd)" || return 1
            files=()
            for file in "$d"/*; do
                [ -f "$file" ] && files+=("$file")
            done
            if (( ${#files[@]} )); then
                ln -s "${files[@]}" "$m"/ || return 1
                rm -f "$m/rtk" "$m/rtk.exe" || return 1
            fi
            d=$m
        fi
        out="$out${out:+:}$d"
    done
    printf '%s' "$out"
}
SAFE_PATH="$(hide_rtk "$PATH")" || { echo "FAIL: cannot build a search path without rtk"; exit 1; }

stdout_file="$tmp/out.txt"
stderr_file="$tmp/err.txt"
run_sut() {
    rm -f "$STUB_MARKER"
    ( cd "$repo" && PATH="$SAFE_PATH" bash "$SUT" "$@" ) >"$stdout_file" 2>"$stderr_file"
    echo $?
}

rc=$(run_sut --branch feat)
check "$rc" "2" "T1 rc"
contains "$(cat "$stderr_file")" "docs-audit-panel: --head is required" "T1 stderr"
check "$(cat "$stdout_file")" "" "T1 stdout"

rc=$(run_sut --head "$head_feat")
check "$rc" "2" "T2 rc"
contains "$(cat "$stderr_file")" "docs-audit-panel: --branch is required" "T2 stderr"
check "$(cat "$stdout_file")" "" "T2 stdout"

unset CR_REQUIRE_CROSS_MODEL CR_PROFILE 2>/dev/null || true
set_policy ""
export STUB_OUT="[docsaudit-1] some finding" STUB_ERR="panel-availability: fake ok" STUB_RC=0
rc=$(run_sut --head "$head_feat" --branch feat)
check "$rc" "0" "T3 rc"
check "$(cat "$stdout_file")" "[docsaudit-1] some finding" "T3 stdout carries the findings"
check "$(cat "$stderr_file")" "docs-audit: round 1 of 3 on feat
panel-availability: fake ok" "T3 stderr carries the round and the availability line"
[ -e "$STUB_MARKER" ] || { echo "FAIL: T3 the critic must run with the policy unset"; fail=1; }

set_policy 0
rc=$(run_sut --head "$head_feat" --branch feat)
check "$rc" "0" "T3b rc"
[ -e "$STUB_MARKER" ] || { echo "FAIL: T3b the critic must run with the policy falsy"; fail=1; }

printf 'not json' > "$HOME/.himmel/config.json"
rc=$(run_sut --head "$head_feat" --branch feat)
check "$rc" "0" "T3c rc"
[ -e "$STUB_MARKER" ] || { echo "FAIL: T3c the critic must run with an unreadable policy file"; fail=1; }
not_contains "$(cat "$stderr_file")" "could not read CR_REQUIRE_CROSS_MODEL" "T3c no policy note"
set_policy ""

ledger="$repo/.git/cr-critic-scores.jsonl"
rm -f "$ledger"
export STUB_RC=1 STUB_OUT="should-be-discarded" STUB_ERR="panel-availability: codex unavailable (quota)"
rc=$(run_sut --head "$head_feat" --branch feat)
check "$rc" "0" "T3d rc (degrade, not abort)"
check "$(cat "$stdout_file")" "" "T3d stdout (findings discarded)"
contains "$(cat "$stderr_file")" "panel-availability: codex unavailable (quota)" "T3d re-emits the availability line"
contains "$(cat "$stderr_file")" "the merge gate holds this head" "T3d names the hold"
[ -e "$STUB_MARKER" ] || { echo "FAIL: T3d stub was never invoked"; fail=1; }
[ ! -e "$ledger" ] || { echo "FAIL: T3d the lane wrote a ledger row of its own"; fail=1; }

rm -f "$STUB_MARKER"
rc=0
( cd "$repo" && TMPDIR="$tmp/no-such-dir" PATH="$SAFE_PATH" bash "$SUT" --head "$head_feat" --branch feat ) \
    >"$stdout_file" 2>"$stderr_file" || rc=$?
check "$rc" "0" "T3e rc"
contains "$(cat "$stderr_file")" "mktemp failed - check free space in TMPDIR) - the merge gate holds" "T3e names the cause and the hold"
[ ! -e "$STUB_MARKER" ] || { echo "FAIL: T3e the panel ran without a temp file"; fail=1; }

mkdir -p "$tmp/beside" "$tmp/alone" "$tmp/folder/rtk" "$tmp/exe"
check "$(hide_rtk ":$tmp/folder::$tmp/alone:")" "$tmp/folder:$tmp/alone" "T3k ignores empty entries and a directory named rtk"
printf '#!/bin/sh\nexit 1\n' > "$tmp/exe/rtk.exe"
chmod +x "$tmp/exe/rtk.exe"
check "$(PATH="$tmp/exe" command -v rtk.exe)" "$tmp/exe/rtk.exe" "T3k rtk.exe resolves before hiding"
filtered="$(hide_rtk "$tmp/exe")" || exit 1
check "$(PATH="$filtered" command -v rtk.exe)" "" "T3k rtk.exe is hidden"
ln -s "$(command -v bash)" "$tmp/beside/bash"
beside_marker="beside-${tmp##*/}"
: > "$tmp/beside/$beside_marker"
for layout in beside alone; do
    printf '#!/bin/sh\n: > "%s"\n' "$tmp/$layout-ran" > "$tmp/$layout/rtk"
    chmod +x "$tmp/$layout/rtk"
    check "$(PATH="$tmp/$layout:$PATH" command -v rtk)" "$tmp/$layout/rtk" "T3k $layout fixture resolves before hiding"
    filtered="$(hide_rtk "$tmp/$layout:$SAFE_PATH")" || exit 1
    check "$(PATH="$filtered" command -v rtk >/dev/null && echo found || echo hidden)" "hidden" "T3k $layout rtk is hidden"
    if [ "$layout" = beside ]; then
        [ -f "${filtered%%:*}/$beside_marker" ] || { echo "FAIL: T3k lost the directory beside rtk"; fail=1; }
        check "$(PATH="$filtered" command -v bash)" "${filtered%%:*}/bash" "T3k the bash beside rtk is still reached"
        if [ -L "$tmp/beside/bash" ] || [ -L "${filtered%%:*}/bash" ]; then
            beside_dir="$(CDPATH='' cd -- "$tmp/beside" && pwd)" || exit 1
            check "$(readlink "${filtered%%:*}/bash")" "$beside_dir/bash" "T3k the original bash is linked"
        else
            cmp -s "$tmp/beside/bash" "${filtered%%:*}/bash" || { echo "FAIL: T3k the copy differs from bash"; fail=1; }
        fi
    fi
    rc=0
    ( cd "$repo" && PATH="$filtered" bash "$SUT" --head "$head_feat" --branch feat ) \
        >"$stdout_file" 2>"$stderr_file" || rc=$?
    check "$rc" "0" "T3k $layout rc"
    contains "$(cat "$stderr_file")" "panel-availability: codex unavailable (quota)" "T3k $layout the script ran the panel"
    [ ! -e "$tmp/$layout-ran" ] || { echo "FAIL: T3k $layout rtk was started"; fail=1; }
done

mkdir -p "$tmp/rtk-stub" "$tmp/vanishing"
RTK_MARKER="$tmp/rtk-called"
cat > "$tmp/rtk-stub/rtk" <<'RTKEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$RTK_MARKER"
[ -z "${RTK_WIPE_TMPDIR:-}" ] || rm -rf "$TMPDIR"
echo "diff --git a/f.txt b/f.txt"
RTKEOF
chmod +x "$tmp/rtk-stub/rtk"
rc=0
( cd "$repo" && RTK_MARKER="$RTK_MARKER" RTK_WIPE_TMPDIR=1 TMPDIR="$tmp/vanishing" PATH="$tmp/rtk-stub:$SAFE_PATH" bash "$SUT" --head "$head_feat" --branch feat ) \
    >"$stdout_file" 2>"$stderr_file" || rc=$?
check "$rc" "0" "T3f rc"
contains "$(cat "$stderr_file")" "panel-availability: codex unavailable (quota)" "T3f keeps the first run's availability row"
contains "$(cat "$stderr_file")" "mktemp failed - check free space in TMPDIR) - the merge gate holds" "T3f names the cause and the hold"

origin_bare="$tmp/origin.git"
git clone -q --bare "$repo" "$origin_bare"
git -C "$origin_bare" symbolic-ref HEAD refs/heads/main
lagging="$tmp/lagging"
git clone -q "$origin_bare" "$lagging"
git -C "$lagging" checkout -q feat
origin_new="$(git -C "$origin_bare" -c user.email=t@t -c user.name=t commit-tree "$head_main^{tree}" -p "$head_main" -m next)"
git -C "$origin_bare" update-ref refs/heads/main "$origin_new"
STUB_ARGS="$tmp/stub-args"
rm -f "$STUB_MARKER" "$STUB_ARGS"
rc=0
( cd "$lagging" && STUB_RC=0 STUB_ARGS="$STUB_ARGS" PATH="$SAFE_PATH" bash "$SUT" --head "$head_feat" --branch feat ) \
    >"$stdout_file" 2>"$stderr_file" || rc=$?
check "$rc" "0" "T3g rc"
contains "$(cat "$STUB_ARGS" 2>/dev/null)" "--base-sha $origin_new" "T3g pins the fetched origin tip"
check "$(git -C "$lagging" rev-parse main)" "$head_main" "T3g local main stayed behind"

git -C "$lagging" remote set-url origin "$tmp/no-such-origin.git"
rm -f "$STUB_MARKER"
rc=0
( cd "$lagging" && STUB_RC=0 PATH="$SAFE_PATH" bash "$SUT" --head "$head_feat" --branch feat ) \
    >"$stdout_file" 2>"$stderr_file" || rc=$?
check "$rc" "7" "T3h rc"
contains "$(cat "$stderr_file")" "docs-audit-panel ABORT - could not fetch origin/main" "T3h names the fetch"
[ ! -e "$STUB_MARKER" ] || { echo "FAIL: T3h the panel ran on an unfetched base"; fail=1; }

nobase="$tmp/nobase"
mkdir -p "$nobase"
(
    cd "$nobase" || exit 1
    git init -q -b trunk .
    git config user.email t@t
    git config user.name t
    git config commit.gpgsign false
    echo base > f.txt
    git add f.txt
    git commit -q -m init
)
nobase_head="$(git -C "$nobase" rev-parse trunk)"
rm -f "$STUB_MARKER"
rc=0
( cd "$nobase" && STUB_RC=0 PATH="$SAFE_PATH" bash "$SUT" --head "$nobase_head" --branch trunk ) \
    >"$stdout_file" 2>"$stderr_file" || rc=$?
check "$rc" "7" "T3i rc (unresolvable diff base aborts)"
contains "$(cat "$stderr_file")" "docs-audit-panel ABORT - diff base " "T3i names the base"
contains "$(cat "$stderr_file")" "does not resolve to a commit. Nothing was reviewed and nothing was recorded" "T3i says nothing was recorded"
[ ! -e "$STUB_MARKER" ] || { echo "FAIL: T3i the panel ran on an unresolvable diff base"; fail=1; }

orphan_head="$(git -C "$repo" -c user.email=t@t -c user.name=t commit-tree "$(git -C "$repo" hash-object -t tree /dev/null)" -m orphan)"
rm -f "$STUB_MARKER"
rc=0
( cd "$repo" && STUB_RC=0 PATH="$SAFE_PATH" bash "$SUT" --head "$orphan_head" --branch feat ) \
    >"$stdout_file" 2>"$stderr_file" || rc=$?
check "$rc" "0" "T3j rc (a failed diff degrades, not aborts)"
contains "$(cat "$stderr_file")" "git diff failed rc=" "T3j names the diff failure"
contains "$(cat "$stderr_file")" "docs-audit: no critic ok row from this run - the merge gate holds this head until a re-run records avail ok" "T3j names the hold"
[ ! -e "$STUB_MARKER" ] || { echo "FAIL: T3j the panel ran after a failed diff"; fail=1; }

set_policy 1
export CR_PROFILE=none
rc=$(run_sut --head "$head_feat" --branch feat)
check "$rc" "0" "T4 rc"
check "$(cat "$stdout_file")" "" "T4 stdout"
check "$(cat "$stderr_file")" "docs-audit: claude-only (CR_PROFILE=none) - cross-model critic not launched; marker stays closed under CR_REQUIRE_CROSS_MODEL until a non-Claude responder exists or CR_PROFILE is unset; with the policy off the marker clears and the merge gate passes" "T4 stderr"
[ ! -e "$STUB_MARKER" ] || { echo "FAIL: T4 stub was invoked under CR_PROFILE=none"; fail=1; }

set_policy ""
rc=$(run_sut --head "$head_feat" --branch feat)
check "$rc" "0" "T4b rc"
[ ! -e "$STUB_MARKER" ] || { echo "FAIL: T4b stub was invoked under CR_PROFILE=none with the policy off"; fail=1; }

set_policy 1
unset CR_PROFILE 2>/dev/null || true
rc=$(run_sut --head "$head_main" --branch main)
check "$rc" "0" "T5 rc"
check "$(cat "$stdout_file")" "" "T5 stdout"
check "$(cat "$stderr_file")" "docs-audit cross-model critic skipped: empty diff (marker will stay closed under CR_REQUIRE_CROSS_MODEL unless another non-Claude avail-ok row exists)" "T5 stderr"
[ ! -e "$STUB_MARKER" ] || { echo "FAIL: T5 stub was invoked on an empty diff"; fail=1; }

set_policy 1
unset CR_PROFILE 2>/dev/null || true
export STUB_RC=7 STUB_OUT="should-be-discarded" STUB_ERR="panel-availability: fake unavailable (rc=7)"
rc=$(run_sut --head "$head_feat" --branch feat)
check "$rc" "7" "T6 rc"
check "$(cat "$stdout_file")" "" "T6 stdout"
expect_abort="docs-audit: round 1 of 3 on feat
/pr-check ABORT - docs-audit critic-panel.sh exit 7: the checkout moved since
step 1, or the captured diff base is not on the base branch's history, so the
review inputs no longer match the branch/SHA/base the ledger would stamp. Nothing
was reviewed and nothing was recorded. Re-run /pr-check from step 1.
docs-audit-panel: the aborted round was given back (round, reviewed head: 0 none)"
check "$(cat "$stderr_file")" "$expect_abort" "T6 stderr exact ABORT block"
[ -e "$STUB_MARKER" ] || { echo "FAIL: T6 stub was never invoked"; fail=1; }

set_policy 1
unset CR_PROFILE 2>/dev/null || true
export STUB_RC=1 STUB_OUT="should-be-discarded" STUB_ERR="panel-availability: fake unavailable (rc=1)"
rc=$(run_sut --head "$head_feat" --branch feat)
check "$rc" "0" "T7 rc (degrade, not abort)"
check "$(cat "$stdout_file")" "" "T7 stdout (findings discarded)"
contains "$(cat "$stderr_file")" "docs-audit cross-model critic unavailable (all critics failed) - record any panel-availability unavailable rows; under CR_REQUIRE_CROSS_MODEL the marker will stay closed until a non-Claude critic records avail ok" "T7 stderr all-critics-failed note"
contains "$(cat "$stderr_file")" "panel-availability: fake unavailable (rc=1)" "T7 stderr re-emits the panel's availability line"
[ -e "$STUB_MARKER" ] || { echo "FAIL: T7 stub was never invoked"; fail=1; }

set_policy 1
unset CR_PROFILE 2>/dev/null || true
export STUB_RC=6 STUB_OUT="should-be-discarded" STUB_ERR="panel-availability: fake unavailable (rc=6)"
rc=$(run_sut --head "$head_feat" --branch feat)
check "$rc" "0" "T7b rc (degrade, not abort)"
check "$(cat "$stdout_file")" "" "T7b stdout (findings discarded)"
contains "$(cat "$stderr_file")" "docs-audit critic panel REFUSED to certify this run (exit 6" "T7b stderr names the refusal"
case "$(cat "$stderr_file")" in *"all critics failed"*) echo "FAIL: T7b exit 6 must not read as all critics failed"; fail=1 ;; esac

for retry_rc in 2 5 6 1; do
    rm -f "$RTK_MARKER"
    rm -f "$tmp/retry-stdin"
    ( cd "$repo" && RTK_MARKER="$RTK_MARKER" STUB_STDIN="$tmp/retry-stdin" STUB_RC="$retry_rc" PATH="$tmp/rtk-stub:$SAFE_PATH" bash "$SUT" --head "$head_feat" --branch feat ) \
        >"$stdout_file" 2>"$stderr_file"
    if [ "$retry_rc" -eq 1 ]; then
        [ -e "$RTK_MARKER" ] || { echo "FAIL: T7d control: rc=1 must retry through rtk"; fail=1; }
        check "$(cat "$RTK_MARKER" 2>/dev/null)" "proxy git diff $head_main...$head_feat" "T7d the rtk retry command and range"
        check "$(cat "$tmp/retry-stdin" 2>/dev/null)" "diff --git a/f.txt b/f.txt" "T7d the panel gets the rtk retry's diff"
    else
        [ ! -e "$RTK_MARKER" ] || { echo "FAIL: T7d rc=$retry_rc must not retry through rtk"; fail=1; }
    fi
done

set_policy 1
unset CR_PROFILE 2>/dev/null || true
export STUB_RC=5 STUB_OUT="[docsaudit-1] unsaved finding" STUB_ERR="panel-availability: fake ok
critic-panel.sh: CR-ledger append failed; review output was emitted but this run is NOT certified"
rc=$(run_sut --head "$head_feat" --branch feat)
check "$rc" "5" "T7f rc (exit 5 aborts)"
check "$(cat "$stdout_file")" "[docsaudit-1] unsaved finding" "T7f findings stay visible"
contains "$(cat "$stderr_file")" "critic-panel.sh: CR-ledger append failed" "T7f keeps the panel's cause"
contains "$(cat "$stderr_file")" "ABORT - docs-audit critic-panel.sh exit 5" "T7f names the abort"
not_contains "$(cat "$stderr_file")" "panel-availability:" "T7f emits no availability row"

cat > "$STUB" <<'RETRYEOF'
#!/usr/bin/env bash
cat >/dev/null
[ -e "$STUB_FIRST" ] || { : > "$STUB_FIRST"; exit 1; }
echo "[docsaudit-2] retry finding"
echo "panel-availability: fake ok" >&2
exit 5
RETRYEOF
rc=0
( cd "$repo" && RTK_MARKER="$RTK_MARKER" STUB_FIRST="$tmp/stub-first" PATH="$tmp/rtk-stub:$SAFE_PATH" bash "$SUT" --head "$head_feat" --branch feat ) \
    >"$stdout_file" 2>"$stderr_file" || rc=$?
check "$rc" "5" "T7g rc (exit 5 on the rtk retry aborts)"
check "$(cat "$stdout_file")" "[docsaudit-2] retry finding" "T7g retry findings stay visible"
not_contains "$(cat "$stderr_file")" "panel-availability:" "T7g emits no availability row"
cp "$tmp/stub.orig" "$STUB"

export STUB_RC=6 STUB_OUT="should-be-discarded" STUB_ERR="critic-panel.sh: could not record certify-refused on the ledger"
rc=$(run_sut --head "$head_feat" --branch feat)
check "$rc" "7" "T7e rc"
check "$(cat "$stdout_file")" "" "T7e stdout"
contains "$(cat "$stderr_file")" "the refusal could not be recorded on the CR ledger" "T7e names the cause"

set_policy 1
unset CR_PROFILE 2>/dev/null || true
export STUB_RC=2 STUB_OUT="should-be-discarded" STUB_ERR="critic-panel: mktemp failed"
rc=$(run_sut --head "$head_feat" --branch feat)
check "$rc" "0" "T7c rc (degrade, not abort)"
contains "$(cat "$stderr_file")" "docs-audit cross-model critic unavailable (exit 2: critic-panel: mktemp failed - check free space in TMPDIR)" "T7c stderr names the mktemp cause"
case "$(cat "$stderr_file")" in *"all critics failed"*) echo "FAIL: T7c exit 2 must not read as all critics failed"; fail=1 ;; esac
export STUB_RC=2 STUB_OUT="should-be-discarded" STUB_ERR="usage: critic-panel.sh [--worktree <path>]"
rc=$(run_sut --head "$head_feat" --branch feat)
contains "$(cat "$stderr_file")" "docs-audit cross-model critic unavailable (exit 2: usage error: usage: critic-panel.sh [--worktree <path>])" "T7c stderr names the usage cause"
case "$(cat "$stderr_file")" in *"mktemp"*) echo "FAIL: T7c usage-error exit 2 must not claim mktemp"; fail=1 ;; esac

set_policy 1
unset CR_PROFILE 2>/dev/null || true
export STUB_RC=9 STUB_OUT="should-be-discarded" STUB_ERR="panel-availability: codex unavailable (not started) reason=same-family-skipped"
rc=$(run_sut --head "$head_feat" --branch feat)
check "$rc" "0" "F2 rc (degrade, not abort)"
check "$(cat "$stdout_file")" "" "F2 stdout (findings discarded)"
contains "$(cat "$stderr_file")" "docs-audit critic panel found no cross-family critic (exit 9" "F2 stderr names exit 9"
case "$(cat "$stderr_file")" in *"all critics failed"*) echo "FAIL: F2 exit 9 must not read as all critics failed"; fail=1 ;; esac
rm -f "$RTK_MARKER"
( cd "$repo" && RTK_MARKER="$RTK_MARKER" STUB_RC=9 PATH="$tmp/rtk-stub:$SAFE_PATH" bash "$SUT" --head "$head_feat" --branch feat ) \
    >"$stdout_file" 2>"$stderr_file"
check "$?" "0" "F2 the rtk-on-PATH run reaches the exit-9 branch and degrades"
contains "$(cat "$stderr_file")" "docs-audit critic panel found no cross-family critic (exit 9" "F2 the rtk-on-PATH run names exit 9"
[ ! -e "$RTK_MARKER" ] || { echo "FAIL: F2 rc=9 must not retry through rtk"; fail=1; }

set_policy 1
unset CR_PROFILE 2>/dev/null || true
export STUB_RC=0 STUB_OUT="[docsaudit-1] some finding" STUB_ERR="panel-availability: fake ok"
rc=$(run_sut --head "$head_feat" --branch feat)
check "$rc" "0" "T8 rc"
check "$(cat "$stdout_file")" "[docsaudit-1] some finding" "T8 stdout carries the findings"
check "$(cat "$stderr_file")" "docs-audit: round 1 of 3 on feat
panel-availability: fake ok" "T8 stderr carries the round and the availability line"
not_contains "$(cat "$stdout_file")" "panel-availability" "T8 stdout must not carry the availability line"
not_contains "$(cat "$stderr_file")" "docsaudit-1" "T8 stderr must not carry the findings"
[ -e "$STUB_MARKER" ] || { echo "FAIL: T8 stub was never invoked"; fail=1; }

bogus_sha="0000000000000000000000000000000000000000"
set_policy 1
unset CR_PROFILE 2>/dev/null || true
export STUB_RC=0 STUB_OUT="MUST-NOT-REVIEW" STUB_ERR="panel-availability: fake ok"
rc=$(run_sut --head "$bogus_sha" --branch feat)
check "$rc" "7" "T9 rc (unresolvable --head aborts)"
check "$(cat "$stdout_file")" "" "T9 stdout empty"
contains "$(cat "$stderr_file")" "--head $bogus_sha does not resolve to a commit in this repo" "T9 ABORT names the argument"
not_contains "$(cat "$stderr_file")" "critic unavailable" "T9 must not report a critic outage for a caller error"
[ ! -e "$STUB_MARKER" ] || { echo "FAIL: T9 the panel was invoked on an unresolvable pin"; fail=1; }

mutant="$root/scripts/cr/docs-audit-panel.mutant.sh"
awk '
    index($0, "git rev-parse --verify --quiet") && index($0, "head^{commit}") { drop = 1 }
    drop && $0 == "fi" { drop = 0; next }
    !drop { print }
' "$SUT" > "$mutant"
if cmp -s "$SUT" "$mutant"; then
    echo "FAIL: T10 control is VACUOUS - the guard-deleting mutation matched nothing, so the mutant IS the fixed script"; fail=1
elif grep -q 'does not resolve to a commit in this repo' "$mutant"; then
    echo "FAIL: T10 control is VACUOUS - the mutant still carries the guard's ABORT message"; fail=1
else
    rm -f "$STUB_MARKER"
    mutant_rc=0
    ( cd "$repo" && PATH="$SAFE_PATH" bash "$mutant" --head "$bogus_sha" --branch feat ) \
        >"$stdout_file" 2>"$stderr_file" || mutant_rc=$?
    check "$mutant_rc" "0" "T10 control reproduces the exact defect (exit 0 on an unresolvable pin)"
    contains "$(cat "$stderr_file")" "docs-audit cross-model critic unavailable - git diff failed rc=" "T10 control RAN and produced the misleading outage message"
fi

unset STUB_RC STUB_OUT STUB_ERR CR_REQUIRE_CROSS_MODEL CR_PROFILE 2>/dev/null || true

fx="$tmp/fx"
mkdir -p "$fx/scripts/cr" "$fx/scripts/lib" "$fx/scripts/guardrails" "$fx/scripts/handover/chief-kit" "$tmp/gh-bin"
find "$DIR" -maxdepth 1 -type f ! -name 'test-*' ! -name critic-panel.sh -exec cp {} "$fx/scripts/cr/" \;
find "$DIR/../lib" -maxdepth 1 -type f ! -name 'test-*' -exec cp {} "$fx/scripts/lib/" \;
cp "$DIR/../guardrails/lib.sh" "$fx/scripts/guardrails/lib.sh"
cp "$DIR/../chokepoints.json" "$fx/scripts/chokepoints.json"
cp "$DIR/../handover/chief-kit/write-verdict.sh" "$DIR/../handover/chief-kit/delta-class.sh" "$fx/scripts/handover/chief-kit/"
git -C "$fx" -c init.defaultBranch=main init -q --separate-git-dir="$tmp/fx.git"
# shellcheck source=../lib/himmel-tmp.sh
# shellcheck disable=SC1091
. "$DIR/../lib/himmel-tmp.sh"
jroot="$(himmel_judge_scratch_root)" || exit 1
mkdir -p "$jroot" && chmod 700 "$jroot" || exit 1
jev="$(mktemp -d "$jroot/docs-audit-panel.XXXXXX")" || exit 1
trap 'rm -rf "$tmp" "$jev"' EXIT

cat > "$fx/scripts/cr/critic-panel.sh" <<'PANELEOF'
#!/usr/bin/env bash
if [ -n "${STUB_STDIN:-}" ]; then cat > "$STUB_STDIN"; else cat >/dev/null; fi
b="" h="" prev=""
for a in "$@"; do
    case "$prev" in
        --branch) b="$a" ;;
        --head) h="$a" ;;
        --context-file) [ -z "${STUB_CTX:-}" ] || cp "$a" "$STUB_CTX" ;;
    esac
    prev="$a"
done
printf '%s\n' "${CR_REVIEW_ROUND:-none}" >> "$STUB_CALLS"
row() { CR_LEDGER="$(git rev-parse --git-common-dir)/cr-critic-scores.jsonl" bash "$(dirname "$0")/ledger-append.sh" avail --branch "$b" --head "$h" --model codex --status "$@" >/dev/null 2>&1; }
case "${STUB_MODE:-ok}" in
    ok) row ok; echo "panel-availability: codex ok" >&2 ;;
    finding) row ok; echo "panel-availability: codex ok" >&2
        CR_LEDGER="$(git rev-parse --git-common-dir)/cr-critic-scores.jsonl" bash "$(dirname "$0")/ledger-append.sh" finding --branch "$b" --head "$h" --model codex --id codex-1 --severity imp --file delta.md --line 1 >/dev/null 2>&1 ;;
    pin) exit 7 ;;
    down) row unavailable --reason timeout; echo "panel-availability: codex unavailable (rc=1) reason=timeout" >&2; exit 1 ;;
    quiet) row unavailable --reason timeout; echo "panel-availability: codex unavailable (rc=1) reason=timeout" >&2 ;;
    nobody) echo "panel-availability: codex unavailable (not started) reason=same-family-skipped" >&2; exit 9 ;;
    lost) exit 5 ;;
esac
PANELEOF
export STUB_CALLS="$tmp/panel-calls"

cat > "$tmp/gh-bin/gh" <<'GHEOF'
#!/usr/bin/env bash
if [ "${1:-}" = api ]; then
    case "${2:-}" in
        'repos/{owner}/{repo}') printf 'main\n'; exit 0 ;;
        'repos/{owner}/{repo}/compare/'*) printf 'ahead\n'; exit 0 ;;
        --paginate) exit 0 ;;
    esac
fi
if [ "${1:-}" = pr ] && [ "${2:-}" = list ]; then
    for a in "$@"; do [ "$a" != number ] || { echo 1; exit 0; }; done
    exit 0
fi
printf 'unexpected gh: %s\n' "$*" >&2
exit 1
GHEOF
chmod +x "$tmp/gh-bin/gh"
for tool in node jq; do ln -s "$(command -v "$tool")" "$tmp/gh-bin/$tool"; done

export HIMMEL_VERDICT_MODEL=claude-opus-5-5 HIMMEL_VERDICT_EFFORT=high HIMMEL_SECRETS_KEYRING=off
export HANDOVER_DIR="$tmp/handover" USER_SLUG=tuser
unset HIMMEL_REPO CR_LEDGER CR_PROFILE CR_REQUIRE_CROSS_MODEL GH_TOKEN GITHUB_TOKEN CLAUDECODE 2>/dev/null || true
set_policy ""
mkdir -p "$HANDOVER_DIR" "$HOME/.config/himmel"
printf '%064d\n' 7 > "$HOME/.config/himmel/go-hmac.key"
chmod 600 "$HOME/.config/himmel/go-hmac.key"

work="$tmp/round work"
git init -q -b main "$work"
git -C "$work" config user.email t@t
git -C "$work" config user.name t
git -C "$work" config commit.gpgsign false
echo base > "$work/README.md"
git -C "$work" add README.md
git -C "$work" commit -q -m init
git init -q --bare "$tmp/round-origin.git"
git -C "$work" remote add origin "$tmp/round-origin.git"
git -C "$work" push -q origin main

docs_commit() {
    printf '%s\n' "$1" >> "$work/$2"
    git -C "$work" add -A
    git -C "$work" commit -q -m "$1"
    head_now="$(git -C "$work" rev-parse HEAD)"
}
docs_branch() {
    rb="$1"
    git -C "$work" checkout -q -b "$rb" main
    docs_commit "$rb one" "$(basename "$rb").md"
}
panel() {
    ( cd "$work" && PATH="$tmp/gh-bin:$SAFE_PATH" STUB_MODE="${1:-ok}" bash "$fx/scripts/cr/docs-audit-panel.sh" --head "$head_now" --branch "$rb" ) >"$stdout_file" 2>"$stderr_file"
    rc=$?
}
rounds() { cat "$work/.git/cr-review-rounds/$rb.round" 2>/dev/null || echo 0; }
calls() { if [ -f "$STUB_CALLS" ]; then wc -l < "$STUB_CALLS" | tr -d ' '; else echo 0; fi; }
rr() { ( cd "$work" && PATH="$tmp/gh-bin:$SAFE_PATH" bash "$fx/scripts/cr/review-round.sh" "$@" ) >"$stdout_file" 2>"$stderr_file"; rc=$?; }

docs_branch docs/count
panel
check "$rc" "0" "R-a rc"
check "$(rounds)" "1" "R-a one panel run counts one round"
check "$(tail -n 1 "$STUB_CALLS")" "1" "R-a the panel is told the round"
contains "$(cat "$stderr_file")" "docs-audit: round 1 of 3 on docs/count" "R-a names the round"
panel
check "$(rounds)" "1" "R-a a second run at the same head reuses the round"

rr judge-go --branch "$rb" --head "$head_now"
check "$rc" "1" "R-c control: below the cap the judge GO is refused"
contains "$(cat "$stderr_file")" "has run 1 of 3 full rounds" "R-c control names the count"

docs_commit "count two" two.md
export STUB_STDIN="$tmp/inc-diff" STUB_CTX="$tmp/inc-ctx"
panel
check "$rc" "0" "R-b round 2 rc"
check "$(rounds)" "2" "R-b round 2 counted"
contains "$(cat "$tmp/inc-diff" 2>/dev/null)" "+count two" "R-b round 2 reviews the new lines"
not_contains "$(cat "$tmp/inc-diff" 2>/dev/null)" "+docs/count one" "R-b round 2 reviews only the increment"
contains "$(cat "$tmp/inc-ctx" 2>/dev/null)" "+docs/count one" "R-b round 2 carries the whole branch as context"
contains "$(cat "$tmp/inc-ctx" 2>/dev/null)" '{"range":["count.md",1,1]}' "R-b the context names the citable lines"
unset STUB_STDIN STUB_CTX
docs_commit "count three" three.md
panel
check "$(rounds)" "3" "R-b round 3 counted"
( cd "$work" && CR_LEDGER="$work/.git/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" avail --branch "$rb" --head "$head_now" --model claude --status ok ) >/dev/null 2>"$stderr_file" \
    || { echo "FAIL: R-c fixture claude row: $(cat "$stderr_file")"; fail=1; }
docs_commit "count four" four.md
before="$(calls)"
panel
check "$rc" "8" "R-b a fourth round is refused"
contains "$(cat "$stderr_file")" "new product work after three rounds" "R-b review-round's own refusal reaches the caller"
contains "$(cat "$stderr_file")" "review-round.sh refused another round on docs/count (reason above). Nothing was reviewed." "R-b the refusal names review-round.sh"
check "$(calls)" "$before" "R-b the panel is not run past the cap"

git -C "$work" push -q origin "$rb"
marker="$work/.git/cr-pending/$rb"
mkdir -p "$(dirname "$marker")"
printf '%s | %s | docs-audit | origin | refs/heads/%s | %s | %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$head_now" "$rb" "$tmp/round-origin.git" "$(git -C "$work" rev-parse main)" > "$marker"
clear_marker() { ( cd "$work" && PATH="$tmp/gh-bin:$SAFE_PATH" bash "$fx/scripts/cr/clear-review-marker.sh" "$rb" ) >"$stdout_file" 2>"$stderr_file"; rc=$?; }
clear_marker
check "$rc" "14" "R-c control: without a judge GO the docs marker stays"
[ -e "$marker" ] || { echo "FAIL: R-c control: the marker is gone without a judge GO"; fail=1; }

ev="$jev/ruling.md"
echo ruling > "$ev"
( cd "$work" && PATH="$tmp/gh-bin:$SAFE_PATH" env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY CLAUDE_CODE_SESSION_ID=judge-sess \
    bash "$fx/scripts/handover/chief-kit/write-verdict.sh" docsj1 GO "$head_now" --pr 1 --evidence-file "$ev" ) >/dev/null 2>"$stderr_file" \
    || { echo "FAIL: R-c fixture verdict: $(cat "$stderr_file")"; fail=1; }
rr judge-go --branch "$rb" --head "$head_now"
check "$rc" "0" "R-c after the cap a judge GO at the head is accepted"
contains "$(cat "$stdout_file")" "docsj1/" "R-c names the record"
clear_marker
check "$rc" "0" "R-c the judge GO then clears the docs marker"
[ ! -e "$marker" ] || { echo "FAIL: R-c the marker is still there after the judge GO"; fail=1; }

docs_branch docs/pin
panel pin
check "$rc" "7" "R-d pin mismatch still aborts"
check "$(rounds)" "0" "R-d a panel that read nothing counts no round"
contains "$(cat "$stderr_file")" "the aborted round was given back" "R-d says it was given back"

docs_branch docs/outage
panel down
check "$rc" "0" "R-d outage degrades"
check "$(rounds)" "0" "R-d no critic answered: no round counted"
contains "$(cat "$stderr_file")" "no external critic answered" "R-d says why"
docs_branch docs/quiet
panel quiet
check "$(rounds)" "0" "R-d a panel that exits 0 with no answer counts no round"

docs_branch docs/nobody
panel nobody
check "$rc" "0" "R-d no cross-family critic degrades"
check "$(rounds)" "0" "R-d no critic dispatched: no round counted"
contains "$(cat "$stderr_file")" "no cross-family critic was dispatched" "R-d says none was dispatched"

docs_branch docs/lost
panel lost
check "$rc" "5" "R-d a panel that cannot record still aborts"
check "$(rounds)" "1" "R-d exit 5 keeps the round, as on a code branch"
[ ! -e "$work/.git/cr-review-rounds/$rb.start.bak" ] || { echo "FAIL: R-d the counted round was not settled"; fail=1; }

docs_branch docs/detached
git -C "$work" checkout -q --detach
before="$(calls)"
panel
check "$rc" "2" "R-d a branch that is not checked out is refused"
check "$(calls)" "$before" "R-d no panel without a counted round"

docs_branch docs/delta
panel
docs_commit "delta two" delta-two.md
panel
docs_commit "delta three" delta.md
reviewed="$head_now"
panel finding
docs_commit "delta four" delta-four.md
panel
check "$rc" "0" "R-b past the cap a finding at the reviewed head buys a delta round"
contains "$(cat "$stderr_file")" "docs-audit: delta round 4 on docs/delta (from $reviewed) - blocking set: Critical or escape-class only" "R-b names the delta round"

docs_branch docs/carry
panel
git -C "$work" checkout -q main
docs_commit "base moves" base-moves.md
git -C "$work" push -q origin main
git -C "$work" checkout -q "$rb"
git -C "$work" merge -q --no-edit main >/dev/null
head_now="$(git -C "$work" rev-parse HEAD)"
before="$(calls)"
panel
check "$rc" "0" "R-b a clean merge of the base is carried"
contains "$(cat "$stderr_file")" "docs-audit: round 1 carried on docs/carry" "R-b says it was carried"
check "$(calls)|$(rounds)" "$before|1" "R-b no panel and no new round on a carried head"

docs_branch feat/code
rr start --branch "$rb" --head "$head_now" --base-sha "$(git -C "$work" rev-parse main)"
check "$(cat "$stdout_file")|$(rounds)" "1|1" "R-e control: a code branch counts as before"

ctx_row() {
    export STUB_CTX="$tmp/ctx-$1"
    rm -f "$STUB_CTX"
    panel
    unset STUB_CTX
    check "$rc|$(rounds)" "0|2" "R-f $1 round 2 runs"
}
for n in gone-a gone-b; do echo "$n text" > "$work/$n.md"; done
awk 'BEGIN { for (i = 1; i <= 20; i++) print "line " i }' > "$work/long.md"
git -C "$work" checkout -q main
git -C "$work" add -A
git -C "$work" commit -q -m "docs to change"
git -C "$work" push -q origin main

rb=docs/gone
git -C "$work" checkout -q -b "$rb" main
git -C "$work" rm -q gone-a.md && git -C "$work" commit -q -m "drop a"
head_now="$(git -C "$work" rev-parse HEAD)"
panel
git -C "$work" rm -q gone-b.md && git -C "$work" commit -q -m "drop b"
head_now="$(git -C "$work" rev-parse HEAD)"
ctx_row gone
contains "$(cat "$tmp/ctx-gone" 2>/dev/null)" "-gone-a text" "R-f a branch that only deletes docs keeps its context"

rb=docs/quoted
git -C "$work" checkout -q -b "$rb" main
docs_commit "quoted one" 'né.md'
panel
docs_commit "quoted two" 'né2.md'
ctx_row quoted
contains "$(cat "$tmp/ctx-quoted" 2>/dev/null)" "+quoted one" "R-f a branch of quoted paths keeps its context"

rb=docs/plus
git -C "$work" checkout -q -b "$rb" main
awk '{ print } NR == 2 { print "++ marker" } NR == 18 { print "late line" }' "$work/long.md" > "$work/long.tmp" && mv "$work/long.tmp" "$work/long.md"
git -C "$work" add -A && git -C "$work" commit -q -m "plus one"
head_now="$(git -C "$work" rev-parse HEAD)"
panel
docs_commit "plus two" plus-two.md
ctx_row plus
contains "$(cat "$tmp/ctx-plus" 2>/dev/null)" '{"range":["long.md",20,20]}' "R-f an added line that begins with ++ is not read as a file header"

cp "$root/scripts/cr/review-round.sh" "$tmp/review-round.keep"
printf '#!/usr/bin/env bash\ncase "$*" in start*) echo 1 ;; *--unanswered*) exit 9 ;; esac\n' > "$root/scripts/cr/review-round.sh"
qb="docs/q;\$(true)"
git -C "$repo" checkout -q -b "$qb" "$head_feat"
export STUB_OUT="" STUB_ERR="panel-availability: fake ok" STUB_RC=0
rc=$(run_sut --head "$head_feat" --branch "$qb")
check "$rc" "0" "R-g rc"
contains "$(cat "$stderr_file")" "abort --unanswered --branch $(printf '%q' "$qb") --head $head_feat" "R-g the recovery command quotes the branch"
unset STUB_OUT STUB_ERR STUB_RC
git -C "$repo" checkout -q feat
cp "$tmp/review-round.keep" "$root/scripts/cr/review-round.sh"

[ "$fail" -eq 0 ] && echo "PASS test-docs-audit-panel" || exit 1
