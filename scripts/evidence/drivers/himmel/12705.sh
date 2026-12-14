#!/usr/bin/env bash
# evidence: a crontab edit made while the real scripts/uninstall.sh runs is kept (the step fails and writes nothing); a re-run strips the Himmel row and keeps the edit, and an undisturbed run strips it with exit 0.
# not-shown: the system cron daemon (a file-backed crontab stand-in answers), an edit landing between the re-read and the write, and the Telegram, plugin and git-hook steps (skipped by flag)
# not-shown: macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-croncas.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/bin" "$w/fix/scripts" || fail "no fixture folders"
export HOME="$w/home"
tab="$w/crontab.txt"
cat > "$w/bin/crontab" <<STUB
#!/usr/bin/env bash
if [ "\${1:-}" = "-l" ]; then
  cat "$tab"
  if [ -e "$w/edit-pending" ]; then rm -f "$w/edit-pending"; echo '30 5 * * * operator-edit' >> "$tab"; fi
  exit 0
fi
if [ "\${1:-}" = "-" ]; then
  cat > "$tab"
  exit 0
fi
exit 1
STUB
printf '#!/usr/bin/env bash\nexit 0\n' > "$w/bin/atq"
chmod +x "$w/bin/crontab" "$w/bin/atq"
export PATH="$w/bin:/usr/local/bin:/usr/bin:/bin"
for c in crontab atq; do
    [ "$(command -v "$c")" = "$w/bin/$c" ] || fail "the $c stand-in is not the $c on PATH"
done
ln -s "$repo/scripts/lib" "$w/fix/scripts/lib"
ln -s "$repo/scripts/luna" "$w/fix/scripts/luna"
git -C "$w/fix" init -q . || fail "no fixture repository"
export HIMMEL_UNINSTALL_REPO_ROOT="$w/fix"

seed() { printf '%s\n' '0 3 * * 0 run-himmel # HIMMEL-Resume-Y' '15 4 * * * unrelated-job' > "$tab"; }
has() { grep -qF "$1" "$tab"; }
uninstall() {
    out="$(cd "$w/fix" && bash "$repo/scripts/uninstall.sh" --yes --skip-plugins --skip-hooks --keep-telegram-state </dev/null 2>&1)"
    rc=$?
    echo "   uninstall exit code: $rc"
    printf '%s\n' "$out" | grep -i 'crontab' | cut -c1-140 | sed 's/^/   | /'
    echo "   crontab after:"
    sed 's/^/   | /' "$tab"
}
bad=""

echo "1. a row is added to the crontab after uninstall has read it"
seed
: > "$w/edit-pending"
uninstall
[ "$rc" -ne 0 ] || bad="$bad [edited run exited 0]"
has operator-edit || bad="$bad [edit lost]"
has HIMMEL-Resume- || bad="$bad [edited run rewrote]"

echo "2. run uninstall again"
uninstall
[ "$rc" -eq 0 ] || bad="$bad [re-run failed]"
has operator-edit || bad="$bad [edit lost on re-run]"
has unrelated-job || bad="$bad [unrelated row lost]"
if has HIMMEL-Resume-; then bad="$bad [row survives]"; fi

echo "3. control: nothing edits the crontab"
seed
uninstall
[ "$rc" -eq 0 ] || bad="$bad [control failed]"
has unrelated-job || bad="$bad [control lost a row]"
if has HIMMEL-Resume-; then bad="$bad [control row survives]"; fi

echo "4. result of the three runs:"
[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
