'use strict';
// Checks each member of a Codex hook chain against the session's hook-integrity pin.
// It lives under .codex/, which Codex's workspace-write sandbox keeps read-only.

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const crypto = require('node:crypto');
const { spawnSync } = require('node:child_process');

const LIB = 'scripts/hooks/hook-integrity.js';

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
    // A record that is gone although the recorder finished vouches for nothing.
    try {
      return fs.readFileSync(path.join(dir, `${sessionId}.recorder`), 'utf8').trim() !== 'done';
    } catch (_e2) {
      return true;
    }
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
    process.stderr.write(`himmel hook-integrity: ${LIB} cannot be vouched for (it is on no commit of the default branch, or the session's pin record is gone), so no check was run. Restore it or start a new session.\n`);
    return 2;
  }
  const integrity = require(libFile);
  const cache = new Map();
  let code = 0;
  let unvouched = null;
  for (const member of process.argv.slice(2)) {
    const verdict = integrity.verifyProjectHookIntegrity(member, sessionId, cache);
    if (verdict.ok) {
      process.stdout.write(`pinned-ok ${member}\n`);
      if (verdict.unvouched && !unvouched) unvouched = member;
    } else {
      integrity.denyIntegrityMismatch(member, verdict.relPath, verdict.reason, sessionId, hookInput);
      code = 2;
    }
  }
  // The notice is told once a session, so a refused tool call, which runs no member,
  // must not use it up. A lifecycle event still runs the members that were not refused.
  const ran = code === 0 || ['SessionStart', 'UserPromptSubmit', 'Stop', 'SessionEnd'].includes(hookInput.hook_event_name);
  const notice = ran && unvouched ? integrity.takeUnvouchedNotice(sessionId, unvouched) : null;
  if (notice) process.stderr.write(`${notice}\n`);
  return code;
}

process.exitCode = main();
