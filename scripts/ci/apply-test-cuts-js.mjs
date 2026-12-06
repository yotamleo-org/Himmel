// Usage: node apply-test-cuts-js.mjs <root> <file>
// Prints one JSON object on stdout: {"tests":[...]} or {"error":"..."}.
// Exit 0 whenever it printed JSON (an unparseable file is an {"error"}); exit 2 on usage.
//
// The parser is @babel/parser, found in the first of $CUT_TOOL_PARSER_DIR or
// <root>/scripts/lint/landmines (the pinned install scripts/lint/check-test-honesty.sh makes).
// No parser found is an error, never a guess: the caller refuses the cut.
//
// Every test()/it() call is listed with its full title (enclosing describe()/suite() titles
// and its own, joined by " > "), the character range of the whole statement, and whether it
// can be removed: only a statement that sits directly in the file or directly in a describe()
// callback, with a title that is a plain string, can be.
import { readFileSync, existsSync } from 'node:fs';
import path from 'node:path';
import { pathToFileURL } from 'node:url';

const [root, file] = process.argv.slice(2);
if (!root || !file) {
  console.error('usage: apply-test-cuts-js.mjs <root> <file>');
  process.exit(2);
}
const out = (o) => process.stdout.write(`${JSON.stringify(o)}\n`);

async function loadParser() {
  const dirs = [process.env.CUT_TOOL_PARSER_DIR, path.join(root, 'scripts/lint/landmines')].filter(Boolean);
  for (const dir of dirs) {
    const pkgDir = path.join(dir, 'node_modules/@babel/parser');
    const pj = path.join(pkgDir, 'package.json');
    if (!existsSync(pj)) continue;
    const pkg = JSON.parse(readFileSync(pj, 'utf8'));
    const dot = pkg.exports?.['.'];
    const rel = typeof dot === 'string' ? dot : (dot?.default ?? dot?.import ?? pkg.main ?? 'lib/index.js');
    const mod = await import(pathToFileURL(path.join(pkgDir, rel)).href);
    return mod.parse ?? mod.default?.parse;
  }
  return null;
}

const UNKNOWN_SUITE = '\u0000?';
const TEST_MODULES = new Set(['node:test', 'vitest', 'bun:test', '@jest/globals', 'mocha']);
const TEST_NAMES = new Set(['test', 'it']);
const SUITE_NAMES = new Set(['describe', 'suite', 'context']);
const MODIFIERS = new Set(['only', 'skip', 'todo', 'concurrent', 'sequential', 'serial', 'fails', 'failing']);

const localBound = new Set();
function patNames(p, add) {
  if (!p) return;
  if (p.type === 'Identifier') add(p.name);
  else if (p.type === 'ObjectPattern') for (const q of p.properties) patNames(q.type === 'RestElement' ? q.argument : q.value, add);
  else if (p.type === 'ArrayPattern') for (const q of p.elements) patNames(q, add);
  else if (p.type === 'AssignmentPattern') patNames(p.left, add);
  else if (p.type === 'RestElement') patNames(p.argument, add);
}
function fromTestModule(init) {
  let n = init;
  if (n && n.type === 'MemberExpression') n = n.object;
  return Boolean(n && n.type === 'CallExpression' && n.callee.type === 'Identifier' && n.callee.name === 'require'
    && n.arguments[0] && n.arguments[0].type === 'StringLiteral' && TEST_MODULES.has(n.arguments[0].value));
}
function collectBindings(node, seen = new Set()) {
  if (!node || typeof node.type !== 'string' || seen.has(node)) return;
  seen.add(node);
  const add = (name) => localBound.add(name);
  switch (node.type) {
    case 'FunctionDeclaration': case 'ClassDeclaration': if (node.id) add(node.id.name); break;
    case 'VariableDeclarator': if (!fromTestModule(node.init)) patNames(node.id, add); break;
    case 'CatchClause': patNames(node.param, add); break;
    case 'ImportDeclaration': if (!TEST_MODULES.has(node.source.value)) for (const s of node.specifiers) add(s.local.name); break;
    default: break;
  }
  if (/Function|Method/.test(node.type)) for (const p of node.params ?? []) patNames(p, add);
  for (const key of Object.keys(node)) {
    if (key === 'loc' || key === 'leadingComments' || key === 'trailingComments' || key === 'innerComments') continue;
    const v = node[key];
    for (const child of Array.isArray(v) ? v : [v]) if (child && typeof child.type === 'string') collectBindings(child, seen);
  }
}

function calleeKind(callee) {
  let node = callee;
  if (node.type === 'MemberExpression' && !node.computed && node.property.type === 'Identifier'
      && MODIFIERS.has(node.property.name)) node = node.object;
  if (node.type !== 'Identifier') return null;
  if (localBound.has(node.name)) return null;
  if (TEST_NAMES.has(node.name)) return 'test';
  if (SUITE_NAMES.has(node.name)) return 'suite';
  return null;
}

function staticTitle(arg) {
  if (!arg) return null;
  if (arg.type === 'StringLiteral') return arg.value;
  if (arg.type === 'TemplateLiteral' && arg.expressions.length === 0) return arg.quasis[0].value.cooked;
  return null;
}

const parse = await loadParser();
if (!parse) {
  out({ error: 'no @babel/parser install found (set CUT_TOOL_PARSER_DIR, or run bun install in scripts/lint/landmines)' });
  process.exit(0);
}
let src;
let ast;
try {
  src = readFileSync(file, 'utf8');
  ast = parse(src, {
    sourceType: 'unambiguous',
    plugins: /\.[cm]?ts$/.test(file) ? ['typescript'] : ['typescript', 'jsx'],
    errorRecovery: false,
    allowReturnOutsideFunction: true,
    allowAwaitOutsideFunction: true,
  });
} catch (e) {
  out({ error: `unparseable: ${e.message}` });
  process.exit(0);
}

const tests = [];
const SKIP_KEYS = new Set(['loc', 'leadingComments', 'trailingComments', 'innerComments']);

function walk(node, chain, clean, stmt) {
  if (!node || typeof node.type !== 'string') return;
  if (node.type === 'ExpressionStatement') {
    walk(node.expression, chain, clean, node);
    return;
  }
  if (node.type === 'CallExpression') {
    const kind = calleeKind(node.callee);
    const title = kind ? staticTitle(node.arguments[0]) : null;
    if (kind === 'test') {
      const direct = Boolean(stmt && stmt.expression === node);
      tests.push({
        title: title === null ? null : [...chain, title].join(' > '),
        line: node.loc.start.line,
        start: direct ? stmt.start : node.start,
        end: direct ? stmt.end : node.end,
        removable: direct && clean && title !== null,
        why: !direct ? 'not a statement of its own' : !clean ? 'registered inside a loop, branch, helper or a suite whose title is not a plain string' : title === null ? 'title is not a plain string' : '',
      });
      return;
    }
    if (kind === 'suite') {
      const inner = [...chain, title === null ? UNKNOWN_SUITE : title];
      for (const arg of node.arguments) {
        if (arg.type !== 'ArrowFunctionExpression' && arg.type !== 'FunctionExpression') continue;
        if (arg.body.type === 'BlockStatement') {
          for (const st of arg.body.body) walk(st, inner, clean && title !== null, null);
        } else {
          walk(arg.body, inner, false, null);
        }
      }
      return;
    }
  }
  for (const key of Object.keys(node)) {
    if (SKIP_KEYS.has(key)) continue;
    const v = node[key];
    for (const child of Array.isArray(v) ? v : [v]) {
      if (child && typeof child.type === 'string') walk(child, chain, false, null);
    }
  }
}
collectBindings(ast.program);
for (const st of ast.program.body) walk(st, [], true, null);
out({ tests });
