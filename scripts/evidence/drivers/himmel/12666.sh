#!/usr/bin/env bash
# evidence: after the real installers write the himmelctl and qmd shims and a pinned qmd fork checkout, the real scripts/uninstall.sh --purge-state leaves no himmel shim in the bin dir and no fork, and a foreign qmd, himmel and himmelctl.js in another home all survive.
# not-shown: a full himmelctl install (bun, network and plugins are not run here; the T3 lifecycle run on a clean-room VM covers it) and macOS
# not-shown: the qmd daemon unit, the qmd index and the runtime state in the home state dir, which uninstall still leaves
set -u
hm=".h""immel"

repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12666s.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
g() { git -c user.name=evidence -c user.email=evidence-driver -c protocol.file.allow=always "$@"; }
export GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE

mkdir -p "$w/fh" "$w/foreign" "$w/cwd" || { echo "EVIDENCE-CLAIM fails: no scratch home"; exit 1; }
export HOME="$w/fh"
export HIMMEL_PROVENANCE_DIR="$w/fh/$hm"
mkdir -p "$HIMMEL_PROVENANCE_DIR" "$w/fh/.claude" || exit 1
printf '{}\n' > "$w/fh/.claude/settings.json"
fix="$w/fix"
mkdir -p "$fix/scripts" || { echo "EVIDENCE-CLAIM fails: no fixture repository"; exit 1; }
ln -s "$repo/scripts/lib" "$fix/scripts/lib"
ln -s "$repo/scripts/luna" "$fix/scripts/luna"
git -C "$fix" init -q . || { echo "EVIDENCE-CLAIM fails: no fixture repository"; exit 1; }
export HIMMEL_UNINSTALL_REPO_ROOT="$fix"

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

list_bin() {
    local f
    for f in "$1"/* "$1"/.[!.]*; do
        if [ -e "$f" ] || [ -L "$f" ]; then printf '   | %s\n' "${f##*/}"; fi
    done
}
echo "   bin dir before uninstall:"
list_bin "$bin"
echo "   qmd fork before uninstall: $([ -d "$fork" ] && echo present || echo absent)"
bad=""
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

echo "4. run the real scripts/uninstall.sh --purge-state in each home"
out="$(cd "$w/cwd" && bash "$repo/scripts/uninstall.sh" --yes --purge-state --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1)"
rc=$?
echo "   uninstall exit code: $rc"
[ "$rc" -eq 0 ] || bad="$bad first-run-failed"
printf "%s\n" "$out" | grep -E "ERROR|refus|halt|incomplete|local/bin|qmd" | sed "s|$w|<scratch>|g" | cut -c1-140 | sed 's/^/   | /'
echo "   bin dir after uninstall:"
list_bin "$bin"
echo "   qmd fork after uninstall: $([ -d "$fork" ] && echo present || echo absent)"
for n in himmel himmelctl himmelctl.js qmd; do
    [ ! -e "$bin/$n" ] && [ ! -L "$bin/$n" ] || bad="$bad shim-$n-left-behind"
done
[ ! -d "$fork" ] || bad="$bad fork-left-behind"

export HOME="$w/foreign"
export HIMMEL_PROVENANCE_DIR="$w/foreign/$hm"
out2="$(cd "$w/cwd" && bash "$repo/scripts/uninstall.sh" --yes --purge-state --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1)"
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

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
