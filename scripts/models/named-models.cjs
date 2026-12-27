'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { check, loadSupportedModels } = require('../lib/supported-models.cjs');

const [policyPath, cadenceRoot] = process.argv.slice(2);
const old = [];
const unread = [];

function judge(where, model) {
  if (model === '' || model.includes('$')) {
    unread.push(`${where} names no readable model`);
    return;
  }
  const res = check(model);
  if (res.code === 'unreadable') unread.push(`the model list ${res.reason}`);
  else if (!res.ok || res.entry.status !== 'current') old.push(`${where} names ${model}`);
}

function readPolicy() {
  let policy;
  try {
    policy = JSON.parse(fs.readFileSync(policyPath, 'utf8'));
  } catch (error) {
    unread.push(`the live model policy ${policyPath} cannot be read (${error.code || 'invalid JSON'})`);
    return;
  }
  const first = policy?.judge_fallback?.order?.[0]?.model;
  if (typeof first !== 'string') unread.push(`the live model policy ${policyPath} names no first judge`);
  else judge('the first judge', first);
}

function entries(dir) {
  try {
    return fs.readdirSync(dir).sort();
  } catch (error) {
    if (error.code !== 'ENOENT') unread.push(`${dir} cannot be read (${error.code})`);
    return [];
  }
}

function commands(text) {
  const out = [];
  const heredocs = [];
  let cur = '';
  let quote = '';
  for (let i = 0; i < text.length; i += 1) {
    const c = text[i];
    if (c === '\\' && quote !== "'") {
      if (text[i + 1] !== '\n') cur += c + (text[i + 1] || '');
      i += 1;
      continue;
    }
    if (quote) {
      if (c === quote) quote = '';
    } else if (c === '"' || c === "'") {
      quote = c;
    } else if (c === '#' && (i === 0 || /[\s;&|]/.test(text[i - 1]))) {
      while (i + 1 < text.length && text[i + 1] !== '\n') i += 1;
      continue;
    } else if (c === '<' && text[i - 1] !== '<') {
      const open = /^<<(?!<)-?[ \t]*\\?(["']?)([A-Za-z_][^\s"'<>;|&()\\]*)\1/.exec(text.slice(i));
      if (open) {
        heredocs.push(open[2]);
        cur += open[0];
        i += open[0].length - 1;
        continue;
      }
    } else if ('\n;|'.includes(c) || (c === '&' && text[i - 1] !== '>' && text[i + 1] !== '>')) {
      out.push(cur);
      cur = '';
      while (c === '\n' && heredocs.length) {
        const end = heredocs.shift();
        while (i + 1 < text.length) {
          const stop = text.indexOf('\n', i + 1);
          const body = text.slice(i + 1, stop < 0 ? text.length : stop);
          i = stop < 0 ? text.length : stop;
          if (body.trim() === end) break;
        }
      }
      continue;
    }
    cur += c;
  }
  out.push(cur);
  return out;
}

const CLAUDE_CALL = /(?:^|[\s/(])claude["']?[ \t]+-|^\s*(?:(?:exec|command)[ \t]+)?["']?(?:[^\s"']*\/)?claude["']?(?:\s|$)/;

function words(line) {
  const out = [];
  let cur = null;
  let quote = '';
  for (let i = 0; i < line.length; i += 1) {
    const c = line[i];
    if (c === '\\' && quote !== "'") {
      cur = (cur ?? '') + (line[i + 1] || '');
      i += 1;
    } else if (quote) {
      if (c === quote) quote = '';
      else cur += c;
    } else if (c === '"' || c === "'") {
      quote = c;
      cur = cur ?? '';
    } else if (/[\s()<>`]/.test(c)) {
      if (cur !== null) out.push(cur);
      cur = null;
    } else {
      cur = (cur ?? '') + c;
    }
  }
  if (cur !== null) out.push(cur);
  return out;
}

function substitution(text) {
  let depth = 1;
  let quote = '';
  for (let i = 0; i < text.length; i += 1) {
    const c = text[i];
    if (c === '\\' && quote !== "'") i += 1;
    else if (quote) {
      if (c === quote) quote = '';
    } else if (c === '"' || c === "'") quote = c;
    else if (c === '(') depth += 1;
    else if (c === ')') depth -= 1;
    if (!depth) return text.slice(0, i);
  }
  return text;
}

function namedModels(line) {
  const found = [];
  const list = words(line);
  for (let i = 0; i < list.length; i += 1) {
    if (list[i] === '--model') found.push(list[i + 1] ?? '');
    else if (list[i].startsWith('--model=')) found.push(list[i].slice('--model='.length));
    else {
      for (let at = list[i].indexOf('$('); at >= 0;) {
        const inner = substitution(list[i].slice(at + 2));
        found.push(...namedModels(inner));
        at = list[i].indexOf('$(', at + 2 + inner.length);
      }
    }
  }
  return found;
}

function readJobs() {
  for (const name of entries(cadenceRoot).filter((n) => n.endsWith('-cadence'))) {
    const dir = path.join(cadenceRoot, name);
    for (const file of entries(dir).filter((n) => n.endsWith('.sh'))) {
      let text;
      try {
        text = fs.readFileSync(path.join(dir, file), 'utf8');
      } catch (error) {
        unread.push(`${name}/${file} cannot be read (${error.code})`);
        continue;
      }
      for (const line of commands(text)) {
        const named = namedModels(line);
        for (const model of named) judge(`${name}/${file}`, model);
        if (!named.length && CLAUDE_CALL.test(line)) {
          unread.push(`${name}/${file} calls claude with no --model`);
        }
      }
    }
  }
}

const list = loadSupportedModels();
if (!list.ok) {
  unread.push(`the model list ${list.path} ${list.reason}`);
} else {
  readPolicy();
  readJobs();
}

const notes = [...new Set(unread)].join('; ');
if (old.length) {
  const rest = notes ? `; not checked: ${notes}` : '';
  console.log(`WARN\tmodels that are not current: ${[...new Set(old)].join('; ')}${rest}`);
} else if (notes) {
  console.log(`INFO\tmodel names not checked: ${notes}`);
} else {
  console.log('OK\tthe first judge and every timed job name a current model');
}
