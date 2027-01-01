#!/usr/bin/env bash
# evidence: with a find that has no -printf, a realpath that has no -m and a head that refuses a negative line count (the BSD forms), silent-worker-act still quotes a silent worker's last words, chief-wait still accepts a console inbox, and install-plugins and uninstall-plugins still print their --help text.
# not-shown: a real macOS userland (the three BSD limits are simulated by PATH shims on Linux) and the changed test suites with their paste, grep, awk and wc forms
# mutate: scripts/machine-setup/install-plugins.sh::sed -n '2,/^set -e/p' "$0" | sed 's/^# \{0,1\}//' | sed '$d'
set -u

src="$PWD/scripts/handover/chief-kit"
# shellcheck source=../../../lib/portable-time.sh
. "$src/../../lib/portable-time.sh" || exit 1
for f in silent-worker-act.sh chief-wait.sh; do
    [ -f "$src/$f" ] || { echo "setup: $f is absent"; exit 2; }
done

w="$(mktemp -d "${TMPDIR:?}/ev-12704.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
live=""
trap '[ -z "$live" ] || kill "$live" 2>/dev/null; rm -rf "$w"' EXIT

fd_bin="$(command -v find)"
rp_bin="$(command -v realpath)"
mkdir -p "$w/shim" "$w/bucket/consoles" "$w/claude/projects/-demo" "$w/home"
cat > "$w/shim/find" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do [ "\$a" != -printf ] || { echo "find: -printf: unknown primary or operator" >&2; exit 1; }; done
exec "$fd_bin" "\$@"
EOF
cat > "$w/shim/realpath" <<EOF
#!/usr/bin/env bash
[ "\${1:-}" != -m ] || { echo "realpath: illegal option -- m" >&2; exit 1; }
exec "$rp_bin" "\$@"
EOF
hd_bin="$(command -v head)"
cat > "$w/shim/head" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = -n ]; then case "\${2:-}" in -*) echo "head: illegal line count -- \$2" >&2; exit 1 ;; esac; fi
exec "$hd_bin" "\$@"
EOF
chmod +x "$w/shim/find" "$w/shim/realpath" "$w/shim/head"
export HOME="$w/home" PATH="$w/shim:$PATH"
bad=""

name=DEMO-1-N1-w-2026-11-25
wdoc="$w/bucket/$name.md"
chief="$w/bucket/chief.md"
printf '# worker\n\n## Results\n' > "$wdoc"
portable_touch_ago 180 "$wdoc"
printf '# chief\n\n## Results\n' > "$chief"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1","lane":"native"}]}\n' "$wdoc" > "$w/fleet.json"
{
    printf '{"type":"custom-title","customTitle":"%s"}\n' "$name"
    printf '{"type":"assistant","message":{"content":[{"type":"text","text":"BLOCKED: the hook refused."}]}}\n'
} > "$w/claude/projects/-demo/s1.jsonl"
sleep 60 &
live=$!
printf '#!/usr/bin/env bash\nprintf "%%s\\t%%s\\topus\\t200000\\n" %s %s\n' "$live" "$name" > "$w/census.sh"
printf '#!/usr/bin/env bash\necho "sent #1 to stub"\n' > "$w/bus.sh"
chmod +x "$w/census.sh" "$w/bus.sh"

act() {
    CLAUDE_CONFIG_DIR="$w/claude" HIMMELCTL_CACHE_DIR="$w/cache" HIMMEL_BUS_NAME=DEMO-chief \
        SILENT_ACT_NUDGE_GRACE_SECS=0 SILENT_ACT_CENSUS="$w/census.sh" SILENT_ACT_BUS="$w/bus.sh" \
        bash "$src/silent-worker-act.sh" --doc "$chief" --fleet "$w/fleet.json" --bucket "$w/bucket" --chief DEMO-chief N1 161 2>&1
}
echo "== a silent worker with a live window, on BSD-style find"
act > /dev/null
out="$(act)"
case "$out" in
    *'last="BLOCKED: the hook refused."'*) echo "   the last words are quoted" ;;
    *) echo "   no last words"; bad="$bad no-last-words" ;;
esac

echo "== chief-wait's inbox check, on BSD-style realpath"
rc=0
out="$(bash "$src/chief-wait.sh" --tick-timeouts "$w/bucket/consoles/demo.md" 2>&1)" || rc=$?
printf '%s\n' "$out" | grep -E '^(ticks=|chief-wait:)' | sed "s|$w|<scratch>|g; s/^/   /"
echo "   exit status $rc ."
case "$rc:$out" in
    0:*ticks=0*) ;;
    *) bad="$bad inbox-refused" ;;
esac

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
