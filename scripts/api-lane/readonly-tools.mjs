import { matchesGlob, resolve } from 'node:path';
import { gitClean } from '../lanes/git-clean.mjs';

const RESULT_BYTES = 16384;
const declarations = [
  ['Read', 'Read a repository-relative file at the reviewed commit. Optional offset is a 1-based line.', 'path'],
  ['Glob', 'List tracked files matching a repository-relative glob (*, **, ?).', 'pattern'],
  ['Grep', 'Find literal text in tracked files and return path:line:text.', 'pattern'],
].map(([name, description, key]) => ({
  name, description, parameters: {
    type: 'object', required: [key], properties: {
      [key]: { type: 'string' },
      ...(name === 'Read' ? { offset: { type: 'integer' } } : {}),
    },
  },
}));

export class ToolRefusal extends Error {}
function deny(message = 'unsafe or unavailable tool input') { throw new ToolRefusal(message); }

function safePath(path) {
  return path && !/[:\\\p{Cc}]/u.test(path) && path.split('/').every(part =>
    part && part !== '.' && part !== '..' && !part.startsWith('-') && !/^\.env|^key-.*\.env$|\.pem$/i.test(part));
}

function bounded(text) {
  const bytes = Buffer.from(text);
  if (bytes.length <= RESULT_BYTES) return text;
  return bytes.subarray(0, RESULT_BYTES - 20).toString('utf8') + '\n[truncated]';
}

export function readonlyTools({ tools, toolRoot, toolRef }, scan) {
  if ([tools, toolRoot, toolRef].every(v => v === undefined)) return null;
  if (tools !== 'Read,Glob,Grep' || !toolRoot || !/^[0-9a-f]{40}$/.test(toolRef)) {
    deny('expected --tools Read,Glob,Grep --tool-root <dir> --tool-ref <40-hex commit>');
  }
  if (['probe', 'batch'].includes(process.env.HIMMEL_API_KIND)) deny('no tools for probe or batch');
  const root = resolve(toolRoot);
  scan({ texts: [], files: [root] });
  function git(...args) {
    try {
      return gitClean(['--no-replace-objects', '-C', root, ...args], {
        encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], timeout: 10000, maxBuffer: args[0] === 'grep' ? 1024 * 1024 : 16 * 1024 * 1024,
      });
    } catch (e) {
      if (args[0] === 'grep' && e.code === 'ENOBUFS' && e.stdout) {
        return e.stdout.slice(0, e.stdout.lastIndexOf('\n') + 1) + '[truncated]';
      }
      if (args[0] === 'grep' && e.status === 1) return '';
      deny('git object read failed');
    }
  }
  if (git('cat-file', '-t', toolRef).trim() !== 'commit' || git('rev-parse', '--show-prefix').trim()) deny();
  const paths = new Set();
  const marked = new Set();
  for (const entry of git('ls-tree', '-rz', toolRef).split('\0')) {
    if (!entry) continue;
    const path = entry.slice(entry.indexOf('\t') + 1);
    if (/(^|\/)\.salus(-profile)?$/.test(path)) marked.add(path.slice(0, path.lastIndexOf('/') + 1));
    if (/^100(644|755) blob /.test(entry) && safePath(path)) paths.add(path);
  }

  function runOne({ name, args }) {
    const spec = declarations.find(d => d.name === name);
    if (!spec || !args || Object.keys(args).some(k => !Object.hasOwn(spec.parameters.properties, k))) deny();
    const value = args[spec.parameters.required[0]];
    if (typeof value !== 'string' || !value || value.length > 1024 || /[\0\r\n]/.test(value)) deny();
    const files = new Set();
    function include(path) {
      if (!paths.has(path)) deny();
      for (const prefix of marked) if (path.startsWith(prefix)) deny('salus path denied');
      files.add(resolve(root, path));
    }

    const lines = [];
    const raw = [];
    let bytes = 0;
    function append(path, line) {
      include(path);
      lines.push(line);
      bytes += Buffer.byteLength(line) + 1;
      return bytes > RESULT_BYTES;
    }
    if (name === 'Read') {
      include(value);
      const offset = args.offset ?? 1;
      if (!Number.isSafeInteger(offset) || offset < 1) deny();
      const blob = git('show', toolRef + ':' + value);
      if (blob.includes('\0')) deny();
      raw.push(blob);
      lines.push(offset === 1 ? blob : blob.split('\n').slice(offset - 1).join('\n'));
    } else if (name === 'Glob') {
      if (!safePath(value) || /[{}()[\]!]/.test(value)) deny();
      if (!/[*?]/.test(value)) include(value);
      for (const path of paths) {
        if (matchesGlob(path, value) && append(path, path)) break;
      }
    } else {
      const hits = git('grep', '-I', '-n', '-z', '-F', '--no-textconv', '-e', value, toolRef, '--');
      let sourceBytes = 0;
      for (const [, file, number, line] of hits.matchAll(/([^\0]+)\0(\d+)\0([^\n]*)\n/gy)) {
        const path = file.slice(toolRef.length + 1);
        if (!file.startsWith(toolRef + ':') || !paths.has(path)) continue;
        if (!files.has(resolve(root, path))) {
          if (files.size >= 64) { lines.push('[truncated]'); break; }
          const object = toolRef + ':' + path;
          sourceBytes += Number(git('cat-file', '-s', object));
          if (sourceBytes > 16 * 1024 * 1024) { lines.push('[truncated]'); break; }
          raw.push(git('show', object));
        }
        if (append(path, path + ':' + number + ':' + line)) break;
      }
      if (hits.endsWith('[truncated]')) lines.push('[truncated]');
    }
    const result = bounded(lines.join('\n'));
    scan({ texts: [result, ...raw], files: [...files] });
    return result;
  }

  let rounds = 0;
  return { declarations, run(calls) {
    if (++rounds > 4 || calls.length > 8) deny('tool limit reached');
    return calls.map(runOne);
  } };
}

export function toolBudget(body, remainingNano, price, cap) {
  const input = BigInt(Buffer.byteLength(JSON.stringify(body)) + 256);
  const room = remainingNano - input * price.input;
  const tokens = room > 0n && price.output > 0n ? room / price.output : 0n;
  return Number(tokens > BigInt(cap) ? cap : tokens);
}
