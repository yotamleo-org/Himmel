#!/usr/bin/env bash
# evidence: after the real installers write the himmelctl and qmd shims and a pinned qmd fork checkout, the real scripts/uninstall.sh --purge-state removes the himmelctl shims and the qmd-daemon.service boot unit and enable link, keeps the fork and the qmd command with it and names both, and a foreign qmd, himmel, himmelctl.js and qmd-daemon.service in another home all survive.
# not-shown: a full himmelctl install (bun, network and plugins are not run here; the T3 lifecycle run on a clean-room VM covers it) and macOS
# not-shown: the qmd index and the runtime state in the home state dir, which uninstall still leaves, and a real systemd user manager (a stub systemctl stands in)
set -u
hm=".h""immel"

repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12666s.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
g() { git -c user.name=evidence -c user.email=evidence-driver -c protocol.file.allow=always "$@"; }
export GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE

mkdir -p "$w/fh/cwd" "$w/foreign/cwd" || { echo "EVIDENCE-CLAIM fails: no scratch home"; exit 1; }
export HOME="$w/fh"
export HIMMEL_PROVENANCE_DIR="$w/fh/$hm"
mkdir -p "$HIMMEL_PROVENANCE_DIR" "$w/fh/.claude" || exit 1
printf '{}\n' > "$w/fh/.claude/settings.json"
fixture_repo() {
    mkdir -p "$1/scripts" || { echo "EVIDENCE-CLAIM fails: no fixture repository"; exit 1; }
    ln -s "$repo/scripts/lib" "$1/scripts/lib"
    ln -s "$repo/scripts/luna" "$1/scripts/luna"
    git -C "$1" init -q . || { echo "EVIDENCE-CLAIM fails: no fixture repository"; exit 1; }
    export HIMMEL_UNINSTALL_REPO_ROOT="$1"
}
fixture_repo "$HOME/fix"

bin="$w/fh/.local/bin"
fork="$w/fh/$hm/qmd-fork"

echo "1. a pinned qmd fork checkout, as qmd_install leaves it (shallow fetch of the pin)"
g init -q "$w/origin"
g -C "$w/origin" config uploadpack.allowAnySHA1InWant true
echo '{}' > "$w/origin/package.json"
g -C "$w/origin" add -A
g -C "$w/origin" commit -q -m pinned
pin="$(git -C "$w/origin" rev-parse HEAD)"
g init -q "$fork"
g -C "$fork" remote add origin "file://$w/origin"
g -C "$fork" fetch -q --depth 1 origin "$pin"
g -C "$fork" checkout -q "$pin"
printf 'ok\n' > "$fork/$hm-build-ok"

echo "2. the shims, written by the real himmelctl launcher writer and the real qmd wrapper writer"
mkdir -p "$bin"
node -e '
const l = require(process.argv[1] + "/scripts/himmelctl/lib/launcher.js");
const sh = "#!/usr/bin/env sh\n# " + l.SHIM_MARKER + "\nexec true\n";
l.writeMarkedLauncher(process.argv[2] + "/himmelctl.js", "\x27use strict\x27;\n// " + l.SHIM_MARKER + "\n");
l.writeMarkedLauncher(process.argv[2] + "/himmelctl", sh, 0o755);
l.writeMarkedLauncher(process.argv[2] + "/himmel", sh, 0o755);
' "$repo" "$bin" >/dev/null 2>&1
(
    # shellcheck source=/dev/null
    . "$repo/scripts/lib/qmd-bin.sh"
    QMD_FORK_DIR="$fork" QMD_FORK_REF="$pin" _qmd_record_pin_ref
    QMD_FORK_DIR="$fork" _qmd_ensure_wrapper
) >/dev/null 2>&1
# shellcheck source=/dev/null
. "$repo/scripts/lib/provenance.sh"
( prov_begin --writer install.sh -- seed-12666 >/dev/null
  prov_record create file "$fork/$hm-build-ok" --pre-absent --post-file "$fork/$hm-build-ok" \
      --scope machine --class code --row qmd-fork --writer qmd-bin.sh --field preexisted=false >/dev/null
  prov_end ok >/dev/null ) 2>/dev/null

echo "2b. the qmd boot unit, written by the real ensure-qmd-daemon.sh --install-boot-unit (a stub of the systemd client makes the link that turns it on)"  # t13b-ok: message text only, starts nothing
bad=""
stub="$w/stub"
mkdir -p "$stub" "$w/foreign/.config/systemd/user"
# shellcheck disable=SC2016
{
    echo '#!/bin/sh'
    echo 'u="$HOME/.config/systemd/user"'
    echo 'if [ "$2" = enable ]; then'
    echo '    mkdir -p "$u/default.target.wants"'
    echo '    ln -sf "$u/$3" "$u/default.target.wants/$3"'
    echo 'fi'
    echo 'exit 0'
} > "$stub/systemctl"
chmod 755 "$stub/systemctl"
unit="$w/fh/.config/systemd/user/qmd-daemon.service"  # t13b-ok: a scratch path only, starts nothing
wants="$w/fh/.config/systemd/user/default.target.wants/qmd-daemon.service"  # t13b-ok: a scratch path only, starts nothing
export QMD_SYSTEMCTL="$stub/systemctl"
bash "$repo/marketplace/plugins/qmd/scripts/ensure-qmd-daemon.sh" --install-boot-unit >/dev/null 2>&1  # t13b-ok: writes a unit file in the scratch home, the stub systemd client starts nothing
[ -f "$unit" ] || bad="$bad unit-not-written"
[ -L "$wants" ] || bad="$bad enable-link-not-written"
echo "   boot unit before uninstall: $([ -f "$unit" ] && echo present || echo absent), enable link: $([ -L "$wants" ] && echo present || echo absent)"

list_bin() {
    local f
    for f in "$1"/* "$1"/.[!.]*; do
        if [ -e "$f" ] || [ -L "$f" ]; then printf '   | %s\n' "${f##*/}"; fi
    done
}
echo "   bin dir before uninstall:"
list_bin "$bin"
echo "   qmd fork before uninstall: $([ -d "$fork" ] && echo present || echo absent)"
for n in himmel himmelctl himmelctl.js qmd; do [ -f "$bin/$n" ] || bad="$bad shim-$n-not-written"; done
[ -d "$fork" ] || bad="$bad fork-not-written"

echo "3. foreign files of the same names in another home: not himmel's, so they must survive"
fbin="$w/foreign/.local/bin"
mkdir -p "$fbin" "$w/foreign/.claude" "$w/foreign/$hm"
printf '{}\n' > "$w/foreign/.claude/settings.json"
printf '#!/bin/sh\necho my own qmd\n' > "$fbin/qmd"
printf '#!/bin/sh\necho my own himmel\n' > "$fbin/himmel"
ln -s "$w/elsewhere" "$fbin/himmelctl.js"
for n in qmd himmel; do cp "$fbin/$n" "$w/keep-$n"; done
funit="$w/foreign/.config/systemd/user/qmd-daemon.service"  # t13b-ok: a scratch path only, starts nothing
printf '[Unit]\nDescription=my own qmd\n[Service]\nExecStart=/bin/true\n' > "$funit"
cp "$funit" "$w/keep-unit"

echo "4. run the real scripts/uninstall.sh --purge-state in each home"
out="$(cd "$HOME/cwd" && bash "$repo/scripts/uninstall.sh" --yes --purge-state --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1)"
rc=$?
echo "   uninstall exit code: $rc"
[ "$rc" -eq 0 ] || bad="$bad first-run-failed"
printf "%s\n" "$out" | grep -E "ERROR|refus|halt|incomplete|local/bin|qmd" | sed "s|$w|<scratch>|g" | cut -c1-140 | sed 's/^/   | /'
echo "   bin dir after uninstall:"
list_bin "$bin"
echo "   qmd fork after uninstall: $([ -d "$fork" ] && echo present || echo absent)"
for n in himmel himmelctl himmelctl.js; do
    [ ! -e "$bin/$n" ] && [ ! -L "$bin/$n" ] || bad="$bad shim-$n-left-behind"
done
[ -f "$bin/qmd" ] || bad="$bad shim-qmd-removed"
grep -q -F "kept: $bin/qmd — the command of the search tool, which is still there" <<<"$out" || bad="$bad shim-qmd-not-named"
[ -d "$fork" ] || bad="$bad fork-removed"
grep -q -F "$hm/qmd-fork (not confirmed)" <<<"$out" || bad="$bad fork-not-named"
echo "   boot unit after uninstall: $([ -e "$unit" ] || [ -L "$unit" ] && echo present || echo absent), enable link: $([ -e "$wants" ] || [ -L "$wants" ] && echo present || echo absent)"
{ [ ! -e "$unit" ] && [ ! -L "$unit" ]; } || bad="$bad boot-unit-left-behind"
{ [ ! -e "$wants" ] && [ ! -L "$wants" ]; } || bad="$bad enable-link-left-behind"

export HOME="$w/foreign"
export HIMMEL_PROVENANCE_DIR="$w/foreign/$hm"
fixture_repo "$HOME/fix"
out2="$(cd "$HOME/cwd" && bash "$repo/scripts/uninstall.sh" --yes --purge-state --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1)"
rc2=$?
echo "   foreign-home uninstall exit code: $rc2"
[ "$rc2" -eq 0 ] || bad="$bad foreign-run-failed"
printf '%s\n' "$out2" | grep -E 'local/bin' | sed "s|$w|<scratch>|g" | cut -c1-140 | sed 's/^/   | /'
echo "   foreign bin dir after uninstall:"
list_bin "$fbin"
for n in qmd himmel; do
    cmp -s "$fbin/$n" "$w/keep-$n" || bad="$bad foreign-$n-lost"
done
[ -L "$fbin/himmelctl.js" ] || bad="$bad foreign-himmelctl.js-lost"
cmp -s "$funit" "$w/keep-unit" || bad="$bad foreign-qmd-daemon.service-lost"  # t13b-ok: failure label text only, starts nothing

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
