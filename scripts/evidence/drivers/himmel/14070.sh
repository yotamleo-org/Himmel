#!/usr/bin/env bash
# evidence: a switched-off graph map, doctor or drift job is not armed, the doctor finds claude in the login folder, and a failed job's warning carries its last error line.
# verify: fix
# mutate: scripts/himmelctl/lib/probes.js::      problems.failing.push(`${job.label} (last run: ${t.lastLine}${why ? `; last error: ${why.slice(0, 200)}` : ''})`);
# not-shown: a real crontab (https://man7.org/linux/man-pages/man5/crontab.5.html) and a real ssh session: a stub table and a bare PATH stand in
set -uo pipefail

repo="${EVIDENCE_REPO:-$PWD}"
cd "$repo" || exit 2
w="$(mktemp -d "${TMPDIR:?}/ev-14070.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/u/.npm-global/bin" "$w/jobs" || exit 2
printf '#!/bin/sh\nprintf "#15 13 * * * /x/run.sh # HIMMEL-%%s\\n" GraphMap-Himmel Doctor DriftFix\n' >"$w/crontab"
printf '#!/bin/sh\necho "999.0.0 (Claude Code)"\n' >"$w/u/.npm-global/bin/claude"
chmod +x "$w/crontab" "$w/u/.npm-global/bin/claude"
printf 'ERR no room on the disk\n[exit rc=1]\n' >"$w/jobs/job.log"

armed="$(HOME="$w/u" GRAPHMAP_CRONTAB="$w/crontab" GRAPHMAP_BAT_DIR="$w/jobs" bash scripts/luna/graphmap-cadence.sh status 2>&1 | grep 'HIMMEL-GraphMap-Himmel' | head -1 | cut -c1-9)"
echo "1. the switched-off job reads: ${armed:-nothing}"
doctor="$(HOME="$w/u" DOCTORCAD_CRONTAB="$w/crontab" DOCTORCAD_RUNNER_DIR="$w/jobs" bash scripts/doctor-cadence.sh status 2>&1 | grep HIMMEL-Doctor | cut -c1-9)"
drift="$(HOME="$w/u" DRIFTFIX_CRONTAB="$w/crontab" DRIFTFIX_BAT_DIR="$w/jobs" bash scripts/upstreams/drift-fix-cadence.sh status 2>&1 | grep HIMMEL-DriftFix | cut -c1-9)"
echo "   the switched-off doctor job: ${doctor:-nothing}; the drift job: ${drift:-nothing}"
found="$(env -u DOCTOR_CLAUDE_BIN -u HIMMEL_DOCTOR_CLAUDE_BIN HOME="$w/u" PATH=/usr/bin:/bin bash scripts/himmel-doctor.sh --only C63 --no-color 2>&1 | grep C63-claude-cli | head -1 | cut -c1-200)"
echo "2. the doctor on claude in the login folder: ${found:-nothing}"
cat >"$w/warn.js" <<'JS'
const fs = require('fs'), Module = require('module'), path = require('path');
const file = path.resolve('scripts/himmelctl/lib/probes.js');
const m = new Module(file);
m.filename = file;
m.paths = Module._nodeModulePaths(path.dirname(file));
m._compile(fs.readFileSync(file, 'utf8') + '\nmodule.exports.run = (s, j) => cadenceRunProblems(parseCadenceStatus(s), j, Date.now());\n', file);
const status = `ARMED      HIMMEL-X (cron: 0 1 * * *)\n  run log  ${process.argv[2]} (last write: 2026-01-01 00:00)\n  last line: [exit rc=1]\n`;
console.log(m.exports.run(status, [{ label: 'harvest', task: 'HIMMEL-X', intervalHours: 24 }]).failing.join(' '));
JS
warning="$(node "$w/warn.js" "$w/jobs/job.log" 2>&1 | head -1)"
echo "3. the warning: ${warning:-none}"

bad=""
[ "$armed/$doctor/$drift" = "not armed/not armed/not armed" ] || bad="$bad armed"
case "$found" in "OK"*"999.0.0"*) ;; *) bad="$bad login-folder" ;; esac
case "$warning" in "harvest "*"ERR no room on the disk"*) ;; *) bad="$bad warning" ;; esac
if [ -z "$bad" ]; then echo "EVIDENCE-CLAIM holds"; exit 0; fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
