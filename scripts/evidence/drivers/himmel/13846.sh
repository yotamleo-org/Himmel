#!/usr/bin/env bash
# evidence: Installing the Mac bridge job over a running one leaves the old job loaded and its file unchanged, both when the new file is rejected and when launchctl refuses the new job.
# verify: fix
# mutate: scripts/himmelctl/lib/bridge-persistence.js::if (replaced) fs.renameSync(backup, plistPath);
set -u
# not-shown: a real Mac's launchd (https://ss64.com/mac/launchctl.html); launchctl and plutil are stand-ins

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
lib="$PWD/scripts/himmelctl/lib/bridge-persistence.js"
w="$(mktemp -d "${TMPDIR:?}/ev-13846.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/agents" || fail "fixture folders"
cat > "$w/bin/launchctl" <<'STUB'
#!/bin/sh
case "$1" in
print) [ -f "$W/loaded" ] && exit 0; exit 113 ;;
bootstrap) [ -n "$BAD_START" ] && grep -q "$BAD_START" "$3" && exit 5; : > "$W/loaded" ;;
bootout) rm -f "$W/loaded" ;;
esac
STUB
cat > "$w/bin/plutil" <<'STUB'
#!/bin/sh
[ -z "$BAD_LINT" ]
STUB
chmod +x "$w/bin/launchctl" "$w/bin/plutil" || fail "stand-ins"

install() {
    BAD_LINT="${2:-}" BAD_START="${3:-}" \
    W="$w" PATH="$w/bin:$PATH" HIMMELCTL_LAUNCH_AGENTS_DIR="$w/agents" \
        node -e 'const r = require(process.argv[1]).installLaunchAgent({ repoRoot: process.argv[2] }); console.log(r.detail); process.exitCode = r.ok ? 0 : 1' "$lib" "$1" >"$w/result"
}

install "$w/standin-old" || fail "the first install failed"
plist="$(echo "$w"/agents/*.plist)"
cp "$plist" "$w/old" || fail "no installed file"

install "$w/standin-new" 1 && fail "a rejected new file was reported as installed"
grep -q 'plutil -lint rejected' "$w/result" || fail "did not reach lint rejection"
[ -f "$w/loaded" ] || fail "a rejected new file stopped the running job"
cmp -s "$plist" "$w/old" || fail "a rejected new file changed the installed file"
echo "rejected new file: old job loaded, file unchanged"

install "$w/standin-new" '' standin-new && fail "a job that did not start was reported as installed"
grep -q 'new plist did not load' "$w/result" || fail "did not reach bootstrap refusal"
[ -f "$w/loaded" ] || fail "a new job that did not start left the bridge down"
cmp -s "$plist" "$w/old" || fail "a new job that did not start left the new file in place"
echo "new job does not start: old job loaded again, file unchanged"
echo "EVIDENCE-CLAIM holds"
