// Runs one check of a project on a call of Grok Build: node project-check.js <check.sh>, the tool call on stdin.
'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { translateToolCall } = require('./harness-tool-translate.js');

const FILE_TOOLS = new Map([
  ['Read', 'Read'], ['Write', 'Write'], ['Edit', 'Edit'], ['MultiEdit', 'MultiEdit'],
  ['StrReplace', 'Edit'], ['Delete', 'Edit'], ['EditNotebook', 'NotebookEdit'],
]);
const FILE_KEYS = ['file_path', 'path', 'target_notebook'];

function refuse(why) {
  process.stderr.write(`himmel: ${why}\n`);
  process.exit(2);
}

function parse(text) {
  try {
    const call = JSON.parse(text);
    return call && call.tool_input && typeof call.tool_input === 'object' ? call : null;
  } catch (_e) {
    return null;
  }
}

// The checks read relative paths from the folder they run in, so a command with a folder of its own is checked there.
function takeFolder(text) {
  const call = parse(text);
  const folder = call && call.tool_name === 'Shell' ? call.tool_input.cwd : '';
  if (typeof folder !== 'string' || folder === '') return { text };
  const cwd = path.resolve(typeof call.cwd === 'string' ? call.cwd : '', folder);
  return { text: JSON.stringify({ ...call, cwd, tool_input: { ...call.tool_input, cwd: '' } }), cwd };
}

function nameFile(text) {
  const call = parse(text);
  if (!call || !FILE_TOOLS.has(call.tool_name)) return text;
  const name = FILE_TOOLS.get(call.tool_name);
  const given = FILE_KEYS.filter((key) => key in call.tool_input);
  if (name === call.tool_name && given.every((key) => key === 'file_path')) return text;
  const file = call.tool_input[given[0]];
  if (typeof file !== 'string' || file === '' || given.some((key) => call.tool_input[key] !== file)) {
    refuse(`${call.tool_name} does not name exactly one file, so the call was refused`);
  }
  const rest = Object.fromEntries(Object.entries(call.tool_input).filter(([key]) => !FILE_KEYS.includes(key)));
  return JSON.stringify({ ...call, tool_name: name, tool_input: { file_path: file, ...rest } });
}

const check = path.resolve(process.argv[2]);
const { text, cwd } = takeFolder(fs.readFileSync(0).toString('utf8'));
const call = translateToolCall(text);
if (call.refuse) refuse(call.refuse);
const input = nameFile(call.text);
const run = spawnSync('bash', [check], { input, cwd, stdio: ['pipe', 'inherit', 'inherit'] });
if (run.status === null) refuse(`${path.basename(check)} could not run${cwd ? ` in ${cwd}` : ''}, so the call was refused`);
process.exit(run.status);
