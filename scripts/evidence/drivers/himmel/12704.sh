#!/usr/bin/env bash
# evidence: with a head that refuses a negative line count (the BSD form), install-plugins and uninstall-plugins still print their --help text.
# not-shown: a real macOS userland (the BSD limit is simulated by a PATH shim on Linux) and the changed test suites with their paste, grep, awk and wc forms
# mutate: scripts/machine-setup/install-plugins.sh::sed -n '2,/^set -e/p' "$0" | sed 's/^# \{0,1\}//' | sed '$d'
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-12704.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

mkdir -p "$w/shim" "$w/home"
hd_bin="$(command -v head)"
cat > "$w/shim/head" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = -n ]; then case "\${2:-}" in -*) echo "head: illegal line count -- \$2" >&2; exit 1 ;; esac; fi
exec "$hd_bin" "\$@"
EOF
chmod +x "$w/shim/head"
export HOME="$w/home" PATH="$w/shim:$PATH"
bad=""

echo "== the installers' --help, on a head with no negative count"
for f in install-plugins.sh uninstall-plugins.sh; do
    rc=0
    out="$(bash "$PWD/scripts/machine-setup/$f" --help 2>&1)" || rc=$?
    case "$rc:$out" in
        0:*'Exit codes'*) echo "   $f prints its usage" ;;
        *) echo "   $f --help failed (exit $rc)"; bad="$bad help-$f" ;;
    esac
done

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
