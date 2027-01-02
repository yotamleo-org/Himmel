#!/usr/bin/env node
// guardrail-skip-in-himmel.js
//
// Runtime-guard wrapper for the THREE generic himmel guardrails that the
// user-level ~/.claude/settings.json declares to protect NON-himmel repos
// (auto-approve-safe-bash, block-edit-on-main, block-read-secrets). A repo that
// ALSO declares the same guardrail at the project level (himmel does, via
// $CLAUDE_PROJECT_DIR) would otherwise fire it TWICE per matching tool call.
// This wrapper removes the duplicate WORK where the project layer already covers the
// guardrail, while keeping it live everywhere else.
//
//   PROJECT ALREADY DECLARES IT  -> exit 0 immediately (cost: one cheap node
//                                   spawn instead of a second bash spawn).
//   ELSEWHERE                    -> run the real bash guardrail, forwarding
//                                   stdin and propagating stdout/stderr + code.
//
// "Project already declares it" is decided by READING the tool call's own
// project settings (self-describing) — so it is correct in the himmel repo root
// AND in any git worktree (.claude/worktrees/<b> or elsewhere), which is where
// parallel himmel work actually runs. A stale exact-root check would miss
// worktrees and re-introduce the double-fire in exactly the parallel case.
//
// Fail-closed: if the bash guardrail cannot be spawned, exit 2 (block). Two of
// the three wrapped hooks are security hooks that MUST fail closed; this path is
// reached ONLY when the project layer does not already cover the guardrail.
//
// Usage (from a user-level hook `command`):
//   <node> guardrail-skip-in-himmel.js <abs-path-to-guardrail.sh>
//   env GUARDRAIL_BASH=<abs-bash> selects the bash used for the real guardrail
//   (the installer bakes the resolved bash; bare `bash` is a last resort).
'use strict';

const fs = require('node:fs');
const path = require('node:path');

const norm = (p) =>
  (p || '').replace(/\\/g, '/').replace(/\/+$/, '');

const script = process.argv[2];
if (!script) {
  process.stderr.write('guardrail-skip-in-himmel: missing script path arg\n');
  process.exit(2);
}

const guardrailName = path.basename(script);

const projectDir = norm(process.env.CLAUDE_PROJECT_DIR);

function projectDeclaresGuardrail() {
  if (!projectDir) return false;
  const settings = path.join(projectDir.replace(/\//g, path.sep), '.claude', 'settings.json');
  let text;
  try {
    text = fs.readFileSync(settings, 'utf8');
  } catch (_e) {
    return false;
  }
  return text.includes(guardrailName);
}

function isCursorCall(text) {
  try {
    return Boolean(JSON.parse(text)?.cursor_version);
  } catch (_e) {
    return false;
  }
}

let input = '';
try {
  input = fs.readFileSync(0).toString('utf8');
} catch (_e) {
  input = '';
}

if (projectDeclaresGuardrail() && !isCursorCall(input)) {
  process.exit(0);
}

const { execFileSync } = require('node:child_process');
const bash = process.env.GUARDRAIL_BASH || 'bash';

let translated;
try {
  translated = require('./lib/harness-tool-translate.js').translateToolCall(input);
} catch (e) {
  translated = { refuse: `harness tool translation failed to load: ${e.message}` };
}
if (translated.refuse) {
  process.stderr.write(`guardrail-skip-in-himmel: ${translated.refuse}\n`);
  process.exit(2);
}
input = translated.text;

try {
  execFileSync(bash, [script], { input, stdio: ['pipe', 'inherit', 'inherit'] });
  process.exit(0);
} catch (e) {
  process.exit(typeof e.status === 'number' ? e.status : 2);
}
