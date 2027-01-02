#!/usr/bin/env bash
# evidence: after the real tmp-reap-cadence.sh arm, the real scripts/uninstall.sh leaves no HIMMEL-TmpReap crontab row, keeps an unrelated row, and a second uninstall with the row already gone succeeds.
# not-shown: the system cron daemon (a file-backed crontab stand-in answers) and the Telegram, plugin and git-hook steps (skipped by flag)
# not-shown: macOS, and the real arm where the scratch root is RAM-backed (the evidence sandbox: the driver then seeds the row it writes)
set -u

repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-tmpreap.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/bin" || { echo "EVIDENCE-CLAIM fails: no scratch home"; exit 1; }
export HOME="$w/home"
tab="$w/crontab.txt"
printf '%s\n' '15 4 * * * unrelated-adopter-job' > "$tab"
cat > "$w/bin/crontab" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = "-l" ]; then
  [ -s "$tab" ] || { echo 'no crontab for evidence' >&2; exit 1; }
  cat "$tab"
  exit 0
fi
if [ "\${1:-}" = "-" ]; then
  cat > "$tab"
  exit 0
fi
exit 1
EOF
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/bin/atq"
chmod +x "$w/bin/crontab" "$w/bin/atq"
export PATH="$w/bin:/usr/local/bin:/usr/bin:/bin"
uninstall_home="$w/home-no-ledger"
fix="$uninstall_home/fix"
mkdir -p "$fix/scripts" || { echo "EVIDENCE-CLAIM fails: no fixture repository"; exit 1; }
ln -s "$repo/scripts/lib" "$fix/scripts/lib"
ln -s "$repo/scripts/luna" "$fix/scripts/luna"
git -C "$fix" init -q . || { echo "EVIDENCE-CLAIM fails: no fixture repository"; exit 1; }
export HIMMEL_UNINSTALL_REPO_ROOT="$fix"

show_tab() { awk '{ if ($NF == "HIMMEL-TmpReap") print $1, $2, $3, $4, $5, "... # HIMMEL-TmpReap"; else print }' "$tab" | sed 's/^/   | /'; }
rows() { grep -c 'HIMMEL-TmpReap' "$tab" || true; }
bad=""

echo "1. arm the hourly temp reaper with the real tmp-reap-cadence.sh"
bash "$repo/scripts/luna/tmp-reap-cadence.sh" arm >"$w/arm.out" 2>&1
arm_rc=$?
echo "   arm exit code: $arm_rc"
if [ "$arm_rc" -ne 0 ]; then
    sed "s|$w|<scratch>|g" "$w/arm.out" | head -n 3 | cut -c1-160 | sed 's/^/   | /'
    if [ "$arm_rc" -eq 3 ] && grep -q "cannot make a scratch file" "$w/arm.out" \
        && ! ( . "$repo/scripts/lib/himmel-tmp.sh" && himmel_tmp_root >/dev/null ); then
        echo "   the real arm refuses a RAM-backed scratch root, so this run seeds the row it writes"
        printf '%s\n' '17 * * * * bash tmp-reap-cadence.sh lock -- bash tmp-reap.sh --apply --max-reap 5000 # HIMMEL-TmpReap' >> "$tab"
    else
        echo "EVIDENCE-CLAIM fails: the real arm failed for a reason other than the RAM-backed scratch root"
        exit 1
    fi
fi
export HOME="$uninstall_home"
echo "   uninstall runs from a home with no install ledger: the row is not recorded there (a lost or never-written ledger)"
echo "   crontab before uninstall ($(rows) HIMMEL-TmpReap row(s)):"
show_tab
[ "$(rows)" -eq 1 ] || bad="$bad arm-left-no-row"

echo "2. run the real scripts/uninstall.sh"
out="$(cd "$fix" && bash "$repo/scripts/uninstall.sh" --yes --skip-plugins --skip-hooks --keep-telegram-state </dev/null 2>&1)"
rc=$?
echo "   uninstall exit code: $rc"
[ "$rc" -eq 0 ] || bad="$bad first-run-failed"
printf '%s\n' "$out" | grep 'HIMMEL-TmpReap' | sed "s|$w|<scratch>|g" | cut -c1-120 | sed 's/^/   | /'
echo "   crontab after uninstall ($(rows) HIMMEL-TmpReap row(s)):"
show_tab
[ "$(rows)" -eq 0 ] || bad="$bad row-survives-uninstall"
[ "$(cat "$tab")" = '15 4 * * * unrelated-adopter-job' ] || bad="$bad unrelated-row-lost"

echo "3. run uninstall again with the row already gone"
out="$(cd "$fix" && bash "$repo/scripts/uninstall.sh" --yes --skip-plugins --skip-hooks --keep-telegram-state </dev/null 2>&1)"
rc=$?
echo "   second uninstall exit code: $rc"
[ "$rc" -eq 0 ] || bad="$bad second-run-failed"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
