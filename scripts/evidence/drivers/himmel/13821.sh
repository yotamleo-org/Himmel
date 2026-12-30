#!/usr/bin/env bash
# verify: feature
# evidence: himmelctl switches off then on gives back the same crontab bytes, refuses a listed-only switch and exits 2 on an unknown id.
# mutate: scripts/himmelctl/lib/switches.js::lines[job.index] = verb === 'on' ? job.line :
set -u
# not-shown: the real crontab, replaced by a stub crontab over a made-up table (https://man7.org/linux/man-pages/man1/crontab.1.html)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

ROOT="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
BIN="$ROOT/scripts/himmelctl/bin.js"
[ -f "$BIN" ] || fail "no himmelctl at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-13821.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" CT="$w/tab"
unset GRAPHMAP_BAT_DIR HIMMEL_CRONTAB_LOCK
mkdir -p "$HOME" "$w/bin"
cat > "$w/bin/crontab" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = -l ]; then cat "$CT"; else cat > "$CT"; fi
STUB
chmod +x "$w/bin/crontab"
export PATH="$w/bin:$PATH"
[ "$(command -v crontab)" = "$w/bin/crontab" ] || fail "the made-up crontab is not the one found"
printf '17 * * * * true # HIMMEL-TmpReap\n#2520# 0 6 * * * true # HIMMEL-Doctor\n' > "$CT"
cp "$CT" "$w/orig"

echo "1. switches off, then on, on a made-up crontab"
node "$BIN" switches off cron:HIMMEL-TmpReap --reason proof || fail "off failed"
grep -q '^#paused .* proof# 17 ' "$CT" || fail "off did not write the pause line"
node "$BIN" switches on cron:HIMMEL-TmpReap --yes || fail "on failed"
cmp -s "$CT" "$w/orig" || fail "off then on changed the table"
echo "2. the operator's pause and an unknown id"
node "$BIN" switches on cron:HIMMEL-Doctor --yes
[ $? -eq 3 ] || fail "a #2520# pause was not refused"
node "$BIN" switches off cron:HIMMEL-Nope --reason proof
[ $? -eq 2 ] || fail "an unknown id did not exit 2"
cmp -s "$CT" "$w/orig" || fail "a refused call changed the table"
echo "3. a listed-only switch"
before="$(find "$HOME" | sort)"
node "$BIN" switches off merge-stops --reason proof 2>/dev/null
[ $? -eq 3 ] || fail "a listed-only switch was not refused"
echo "refused with exit 3"
[ "$(find "$HOME" | sort)" = "$before" ] || fail "a refused call wrote under the home"
echo "EVIDENCE-CLAIM holds"
