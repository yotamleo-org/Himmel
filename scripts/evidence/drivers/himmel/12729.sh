#!/usr/bin/env bash
# evidence: the selector lists the state database suite when a change adds, edits or removes a state database reference, keeps an unrelated change off it, and the verdict gate fails when that suite has no verdict.
# not-shown: the CI shard planner and the Linux shards that run the selected suites, and the real state database lint; the fixture suite is a stub that exits 0
set -u

root="$PWD"
src="$root/scripts/cr/impacted-suites.sh"
real="$root/scripts/evidence/drivers/himmel/12684.sh"
[ -f "$src" ] || { echo "setup: $src is absent"; exit 2; }
[ -f "$real" ] || { echo "setup: $real is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-12729.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t HOME="$w/home"
mkdir -p "$w/home"
unset HIMMEL_SUITES_LOCAL HIMMEL_FAST_LOCAL_CLOSURE

r="$w/repo"
suite=scripts/lint/test-check-state-db-writes.sh
mkdir -p "$r/scripts/lint" "$r/scripts/other" "$r/scripts/evidence/drivers/himmel"
printf '#!/usr/bin/env bash\nexit 0\n' > "$r/$suite"
printf 'echo parity\n' > "$r/scripts/lint/flag-parity.sh"
dbf='himmel'-'state.db'
tick=scripts/handover/chief-kit/test-tick-state-db.sh
mkdir -p "$r/scripts/handover/chief-kit"
printf '#!/usr/bin/env bash\nexit 0\n' > "$r/$tick"
printf 'echo reader\nsqlite3 -readonly "$%s/%s" "SELECT 1"\n' HIMMEL_STATE_DB_DIR "$dbf" > "$r/scripts/other/reader.sh"
printf 'echo plain\n' > "$r/scripts/other/plain.sh"
git init -q -b main "$r" || { echo "setup: no fixture repository"; exit 2; }
git -C "$r" add -A || { echo "setup: no base index"; exit 2; }
git -C "$r" commit -q -m base || { echo "setup: no base commit"; exit 2; }
base="$(git -C "$r" rev-parse HEAD)"

branch() { git -C "$r" checkout -q -b "$1" "$base" || { echo "setup: no branch $1"; exit 2; }; }
commit() {
    git -C "$r" add -A || { echo "setup: cannot stage $1"; exit 2; }
    git -C "$r" commit -q -m "$1" || { echo "setup: cannot commit $1"; exit 2; }
}
branch driver-added
cp "$real" "$r/scripts/evidence/drivers/himmel/12684.sh" || { echo "setup: cannot copy the driver"; exit 2; }
commit driver
branch reader-added
printf 'sqlite3 -readonly "$%s/%s" "SELECT 2"\n' HIMMEL_STATE_DB_DIR "$dbf" > "$r/scripts/other/fresh-reader.sh"
commit reader
branch tick-literal
printf 'unit=%s\n' 'himmel'-'state-ledger' > "$r/scripts/other/unit.sh"
commit tick
branch reader-removed
printf 'echo reader\n' > "$r/scripts/other/reader.sh"
commit removal
branch unrelated
printf 'echo parity2\n' >> "$r/scripts/lint/flag-parity.sh"
printf 'echo plain2\n' >> "$r/scripts/other/plain.sh"
commit unrelated

select_for() { (cd "$r" && bash "$src" "$base..$1" --shell 2>&1); }
verdicts() { (cd "$r" && printf '%s\n' "$2" | bash "$src" --check "$base..$1" 2>&1); }
has_entry() {
    local rc=0
    printf '%s\n' "$1" | grep -qxF -- "$2" || rc=$?
    case "$rc" in 0) echo yes ;; 1) echo no ;; *) echo "grep-error-$rc" ;; esac
}
selected() { has_entry "$1" "$suite"; }

bad=""
echo "== selection (the state database suite is $suite)"
for c in driver-added:the-original-driver-added reader-added:a-fresh-outside-reader reader-removed:a-reference-removed unrelated:an-unrelated-change; do
    b="${c%%:*}"
    sel_rc=0
    out="$(select_for "$b")" || sel_rc=$?
    got="$(selected "$out")"
    echo "   ${c#*:}: selected=$got"
    [ "$sel_rc" -eq 0 ] || bad="$bad $b-selector-exit-$sel_rc"
    if [ "$b" = unrelated ]; then
        [ "$got" = no ] || bad="$bad unrelated-change-selects-it"
    else
        [ "$got" = yes ] || bad="$bad $b-misses-it"
    fi
done

echo "== a changed tick literal selects the tick suite and not the state database suite"
sel_rc=0
out="$(select_for tick-literal)" || sel_rc=$?
got_tick="$(has_entry "$out" "$tick")"
echo "   a-tick-literal-added: tick suite selected=$got_tick, state database suite selected=$(selected "$out")"
[ "$sel_rc" -eq 0 ] || bad="$bad tick-literal-selector-exit-$sel_rc"
[ "$got_tick" = yes ] || bad="$bad tick-literal-misses-the-tick-suite"
[ "$(selected "$out")" = no ] || bad="$bad tick-literal-selects-the-state-database-suite"

echo "== verdict gate on the fresh outside reader"
pass="SUITE $suite = PASS"
tick_pass="SUITE $tick = PASS"
check_rc() { local out; out="$(verdicts reader-added "$1")"; echo "$?"; }
v_pass="$(check_rc "$pass
$tick_pass")"
v_skip="$(check_rc "SUITE $suite = SKIP not runnable on this platform
$tick_pass")"
v_none="$(check_rc "$tick_pass")"
v_fail="$(check_rc "SUITE $suite = FAIL
$tick_pass")"
echo "   PASS verdict exit: $v_pass"
echo "   SKIP with a reason exit: $v_skip"
echo "   no verdict for the suite exit: $v_none"
echo "   a FAIL verdict exit: $v_fail"
[ "$v_pass" = 0 ] || bad="$bad pass-refused"
[ "$v_skip" = 0 ] || bad="$bad skip-refused"
[ "$v_none" = 1 ] || bad="$bad omitted-suite-not-refused-with-1"
[ "$v_fail" = 1 ] || bad="$bad failed-suite-not-refused-with-1"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
