#!/usr/bin/env bash
# evidence: with a find that has no -printf and a realpath that has no -m (the BSD forms), silent-worker-act still quotes a silent worker's last words and chief-wait still accepts a console inbox.
# not-shown: a real macOS userland; the two BSD limits are simulated by PATH shims on Linux
# not-shown: the changed test suites and their head, paste, grep, awk and wc forms
set -u

src="$PWD/scripts/handover/chief-kit"
for f in silent-worker-act.sh chief-wait.sh; do
    [ -f "$src/$f" ] || { echo "setup: $f is absent"; exit 2; }
done

w="$(mktemp -d "${TMPDIR:?}/ev-12704.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
live=""
trap '[ -z "$live" ] || kill "$live" 2>/dev/null; rm -rf "$w"' EXIT

real_find="$(command -v find)"
real_realpath="$(command -v realpath)"
mkdir -p "$w/shim" "$w/bucket/consoles" "$w/claude/projects/-demo" "$w/home"
cat > "$w/shim/find" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do [ "\$a" != -printf ] || { echo "find: -printf: unknown primary or operator" >&2; exit 1; }; done
exec "$real_find" "\$@"
EOF
cat > "$w/shim/realpath" <<EOF
#!/usr/bin/env bash
[ "\${1:-}" != -m ] || { echo "realpath: illegal option -- m" >&2; exit 1; }
exec "$real_realpath" "\$@"
EOF
chmod +x "$w/shim/find" "$w/shim/realpath"
export HOME="$w/home" PATH="$w/shim:$PATH"
bad=""

name=DEMO-1-N1-w-2026-11-25
wdoc="$w/bucket/$name.md"
chief="$w/bucket/DEMO-chief-2026-11-25.md"
printf '# worker\n\n## Results\n' > "$wdoc"
touch -d '3 hours ago' "$wdoc"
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
echo "   exit=$rc"
case "$rc:$out" in
    0:*ticks=0*) ;;
    *) bad="$bad inbox-refused" ;;
esac

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
