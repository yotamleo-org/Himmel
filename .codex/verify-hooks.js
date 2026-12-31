'use strict';
// Checks each member of a Codex hook chain against the session's hook-integrity pin.
// It lives under .codex/, which Codex's workspace-write sandbox keeps read-only.

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawnSync } = require('node:child_process');

const LIB = 'scripts/hooks/hook-integrity.js';
const REPAIR_REFUSE_ENV = [
  'GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_INDEX_FILE',
  'GIT_OBJECT_DIRECTORY', 'GIT_ALTERNATE_OBJECT_DIRECTORIES', 'GIT_PREFIX',
  'GIT_IMPLICIT_WORK_TREE', 'GIT_GRAFT_FILE', 'GIT_REPLACE_REF_BASE', 'GIT_SHALLOW_FILE',
  'GIT_CONFIG', 'GIT_CONFIG_PARAMETERS', 'GIT_CONFIG_COUNT',
  'GIT_CONFIG_GLOBAL', 'GIT_CONFIG_SYSTEM', 'GIT_EXEC_PATH',
];

const project = process.env.CLAUDE_PROJECT_DIR;
const hookInput = JSON.parse(fs.readFileSync(0, 'utf8'));
const sessionId = hookInput.session_id;
const libFile = path.join(project, LIB);

// The pin checker is itself a file a thread can rewrite, so its bytes must be on
// the recorded default branch's history before it is loaded.
function libVouched() {
  if (process.env.HIMMEL_HOOK_INTEGRITY_BYPASS_OK === '1') return true;
  const dir = process.env.HIMMEL_HOOK_INTEGRITY_DIR
    || path.join(os.homedir(), '.claude', 'himmel', 'hook-integrity');
  let record;
  try {
    record = JSON.parse(fs.readFileSync(path.join(dir, `${sessionId}.json`), 'utf8'));
  } catch (_e) {
    return true;
  }
  if (!record.git_dir || !record.anchor_ref) return true;
  const bytes = fs.readFileSync(libFile);
  const blob = crypto.createHash('sha1').update(`blob ${bytes.length}\0`).update(bytes).digest('hex');
  const git = (...args) => String(spawnSync('git', [`--git-dir=${record.git_dir}`, ...args], { encoding: 'utf8', timeout: 5000 }).stdout || '').trim();
  return git('rev-parse', '--verify', '--quiet', `${record.anchor_ref}:${LIB}`) === blob
    || git('log', '--full-history', `--find-object=${blob}`, '--format=%H', '-n', '1', record.anchor_ref, '--', LIB) !== '';
}

function main() {
  if (!libVouched()) {
    process.stderr.write(`himmel hook-integrity: ${LIB} is on no commit of the default branch, so no check can be vouched for. Restore it, or restart with HIMMEL_HOOK_INTEGRITY_BYPASS_OK=1 set in the launching shell.\n`);
    return 2;
  }
  const integrity = require(libFile);
  const cache = new Map();
  let code = 0;
  for (const member of process.argv.slice(2)) {
    const verdict = integrity.verifyProjectHookIntegrity(member, sessionId, cache);
    if (verdict.ok) {
      process.stdout.write(`pinned-ok ${member}\n`);
    } else if (integrity.repairSkip(member, verdict, hookInput, sessionId, REPAIR_REFUSE_ENV)) {
      process.stderr.write(`himmel hook-integrity: REPAIR ${integrity.repairCommand(hookInput)} — ${path.basename(member)} drifted from its pin and was not run for this call\n`);
    } else {
      integrity.denyIntegrityMismatch(member, verdict.relPath, verdict.reason, sessionId, hookInput, REPAIR_REFUSE_ENV);
      code = 2;
    }
  }
  return code;
}

process.exitCode = main();
