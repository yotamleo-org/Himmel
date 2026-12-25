#!/usr/bin/env bash
# evidence: the tick suite's TK5 name check passes on a tracked tree that holds the 12728 proof driver and a new evidence driver, still fails on a tracked file in a folder with a lookalike name, fails on the 12728 driver once the exception for the drivers folder is taken out, and normal lint still refuses a state database write in an evidence driver.
# mutate: scripts/handover/chief-kit/test-tick-state-db.sh::-e '^scripts/evidence/drivers/'
# not-shown: the other tick suite rows including the TK11 timing rows, the CI shard that runs the suite, and the full lint suite; this driver runs only the TK5 row and the lint itself on small fixture trees
set -u

suite=scripts/handover/chief-kit/test-tick-state-db.sh
lint="$PWD/scripts/lint/check-state-db-writes.sh"
[ -f "$suite" ] || { echo "setup: $suite is absent"; exit 2; }
[ -f "$lint" ] || { echo "setup: $lint is absent"; exit 2; }
[ -f scripts/evidence/drivers/himmel/12728.sh ] || { echo "setup: the 12728 driver is absent"; exit 2; }
command -v git >/dev/null 2>&1 || { echo "setup: git is absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-12731.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir "$w/tmp" || { echo "setup: no disk scratch root"; exit 2; }
export HIMMEL_TMP_ROOT="$w/tmp"

nm="himmel"
nm="$nm-state"

bad=""
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }

fx="$w/tree"
mkdir -p "$fx"
tar --exclude=node_modules -cf - scripts marketplace 2>/dev/null | tar -x -C "$fx"
git -C "$fx" init -q
git -C "$fx" add -A >/dev/null 2>&1
echo "tracked files in the fixture tree: $(git -C "$fx" ls-files | wc -l | tr -d ' ')"
echo "12728 driver is tracked there: $(git -C "$fx" ls-files --error-unmatch scripts/evidence/drivers/himmel/12728.sh >/dev/null 2>&1 && echo yes || echo no)"

tk5() {
    TK_TREE="$fx" TK_ROWS=TK5 bash "$fx/$suite" >"$w/tk5.out" 2>&1
    tk_rc=$?
    grep -E '^(ok|FAIL|SKIP) - ' "$w/tk5.out" | sed -E "s/$nm/<name>/g; s/^/   /"
}
git_line_ok() { grep -q '^ok - TK5 git grep .*lists only' "$w/tk5.out"; }
git_line_ran() { grep -q '^ok - TK5 git grep .*finds the state files' "$w/tk5.out"; }
out_has() { has "$(cat "$w/tk5.out")" "$1"; }

echo
echo "== 1. tracked tree as shipped: TK5 passes and its git assertion runs"
tk5
echo "   exit code is 0: $([ "$tk_rc" -eq 0 ] && echo yes || echo no)"
echo "   the tracked-file assertion ran: $(git_line_ran && echo yes || echo no)"
echo "   the name check passed: $(git_line_ok && echo yes || echo no)"
[ "$tk_rc" -eq 0 ] || bad="$bad shipped-tk5-failed"
git_line_ran || bad="$bad git-assertion-skipped"
git_line_ok || bad="$bad name-check-not-passed"

echo
echo "== 2. a new evidence driver that names the database passes"
printf '%s\n' "# reads $nm" >"$fx/scripts/evidence/drivers/himmel/99999.sh"
git -C "$fx" add -A >/dev/null 2>&1
tracked="$(git -C "$fx" ls-files scripts/evidence/drivers/himmel/99999.sh)"
tk5
echo "   the new driver is tracked: $([ -n "$tracked" ] && echo yes || echo no)"
echo "   exit code is 0: $([ "$tk_rc" -eq 0 ] && echo yes || echo no)"
echo "   the name check passed: $(git_line_ok && echo yes || echo no)"
[ -n "$tracked" ] || bad="$bad new-driver-not-tracked"
[ "$tk_rc" -eq 0 ] || bad="$bad new-driver-rejected"
git_line_ok || bad="$bad new-driver-check-not-passed"
git -C "$fx" rm -qf scripts/evidence/drivers/himmel/99999.sh

echo
echo "== 3. a new file outside that folder is rejected, also in a folder with a lookalike name"
mkdir -p "$fx/scripts/evidence/drivers-x"
for f in scripts/evidence/99999.sh scripts/evidence/drivers-x/99999.sh; do
    printf '%s\n' "# reads $nm" >"$fx/$f"
    git -C "$fx" add -A >/dev/null 2>&1
    tk5
    echo "   $f: exit code is 1: $([ "$tk_rc" -eq 1 ] && echo yes || echo no)"
    echo "   it is named: $(out_has "$f" && echo yes || echo no)"
    echo "   the 12728 driver is not named: $(out_has himmel/12728.sh && echo no || echo yes)"
    [ "$tk_rc" -eq 1 ] || bad="$bad outside-not-rejected"
    out_has "$f" || bad="$bad outside-not-named"
    out_has himmel/12728.sh && bad="$bad allowed-driver-named"
    git -C "$fx" rm -qf "$f"
done

echo
echo "== 4. control: with the exception for the drivers folder taken out of the suite, TK5 fails on that driver"
pat=" -e '^scripts/evidence/drivers/'"
src_text="$(cat "$fx/$suite")"
ctl_text="${src_text//"$pat"/}"
echo "   the exception was present and is now removed: $([ "$src_text" != "$ctl_text" ] && echo yes || echo no)"
[ "$src_text" != "$ctl_text" ] || bad="$bad exception-not-found"
printf '%s\n' "$ctl_text" >"$fx/$suite"
tk5
echo "   exit code is 1: $([ "$tk_rc" -eq 1 ] && echo yes || echo no)"
echo "   names the 12728 driver: $(out_has scripts/evidence/drivers/himmel/12728.sh && echo yes || echo no)"
[ "$tk_rc" -eq 1 ] || bad="$bad control-not-red"
out_has scripts/evidence/drivers/himmel/12728.sh || bad="$bad control-not-named"

echo
echo "== 5. normal lint still refuses a state database write in an evidence driver"
wr="$w/wr"
mkdir -p "$wr/scripts/evidence/drivers/himmel" "$wr/scripts/state" "$wr/marketplace"
cli=sqlite3
printf '%s\n' "$cli \"\$w/db/$nm.db\" 'delete from t'" >"$wr/scripts/evidence/drivers/himmel/2.sh"
wr_out="$(bash "$lint" --root "$wr" 2>&1)"
wr_rc=$?
printf '%s\n' "$wr_out" | sed 's/^/   /'
echo "   exit code is 1: $([ "$wr_rc" -eq 1 ] && echo yes || echo no)"
echo "   names the driver: $(has "$wr_out" "STATE-DB-WRITE scripts/evidence/drivers/himmel/2.sh:1 sqlite3" && echo yes || echo no)"
[ "$wr_rc" -eq 1 ] || bad="$bad write-not-refused"
has "$wr_out" "STATE-DB-WRITE scripts/evidence/drivers/himmel/2.sh:1 sqlite3" || bad="$bad write-not-named"

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
