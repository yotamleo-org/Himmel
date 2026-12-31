import { markdownToAdf, needsTickPad } from './adf.js';
import { adfToPlainText, type ADFDocument, type ADFRenderNode } from './adf-render.js';

interface Run {
  text: string;
  strong: boolean;
  em: boolean;
  code: boolean;
  href?: string;
}

const INLINE_TYPES = new Set(['text', 'hardBreak', 'mention', 'emoji', 'inlineCard']);

const childrenOf = (node: ADFRenderNode): ADFRenderNode[] =>
  (Array.isArray(node.content) ? node.content : []).filter((n) => n !== null && typeof n === 'object');

function inlineText(node: ADFRenderNode): string {
  if (node.type === 'hardBreak') return '\n';
  if (node.type === 'text') return typeof node.text === 'string' ? node.text : '';
  if (node.type === 'inlineCard') return typeof node.attrs?.url === 'string' ? node.attrs.url : '';
  return adfToPlainText(node);
}

function joinRuns(runs: Run[]): Run[] {
  const out: Run[] = [];
  for (const run of runs) {
    if (run.text === '') continue;
    const last = out.at(-1);
    if (last && last.strong === run.strong && last.em === run.em && last.code === run.code && last.href === run.href) {
      last.text += run.text;
    } else {
      out.push({ ...run });
    }
  }
  return out;
}

const toRuns = (nodes: ADFRenderNode[]): Run[] =>
  joinRuns(nodes.map((node) => {
    const marks = Array.isArray(node.marks) ? node.marks : [];
    const has = (type: string): boolean => marks.some((m) => m.type === type);
    const href = marks.find((m) => m.type === 'link')?.attrs?.href;
    const code = has('code');
    return {
      text: inlineText(node),
      strong: has('strong') && !code,
      em: has('em') && !code,
      code,
      ...(typeof href === 'string' ? { href } : {}),
    };
  }));

const spacesOutsideMarks = (runs: Run[]): Run[] =>
  joinRuns(runs.flatMap((run) => {
    if (!run.strong && !run.em) return [run];
    const [, before, core, after] = /^(\s*)([^]*?)(\s*)$/.exec(run.text)!;
    const space = (text: string): Run => ({ text, strong: false, em: false, code: false });
    return [space(before), { ...run, text: core }, space(after)];
  }));

const longestTicks = (text: string): number => Math.max(0, ...Array.from(text.matchAll(/`+/g), (m) => m[0].length));

function codeSpan(text: string): string {
  const ticks = '`'.repeat(longestTicks(text) + 1);
  const pad = needsTickPad(text) ? ' ' : '';
  return `${ticks}${pad}${text}${pad}${ticks}`;
}

const WORD = /[\p{L}\p{N}]/u;

function escapeText(text: string, delimiterFollows: boolean): string {
  const escaped = text.replace(/(\\*)([*_`[\]#])/g, (all: string, slashes: string, ch: string, at: number) => {
    const before = text.slice(0, at);
    const after = text.slice(at + all.length);
    const insideWord = ch === '_' && WORD.test(before.slice(-1)) && WORD.test(after.slice(0, 1));
    const plainHash = ch === '#' && !/(?:^|\n)\s*$/.test(before) && !/^#*\s*$/.test(after);
    if (slashes === '' && (insideWord || plainHash)) return ch;
    return `${slashes}${slashes}\\${ch}`;
  });
  return delimiterFollows ? escaped.replace(/\\+$/, '$&$&') : escaped;
}

const encodeHref = (href: string): string => href.replace(/[()\\`]/g, (c) => `%${c.charCodeAt(0).toString(16).toUpperCase()}`);

function renderRun(run: Run, escape: boolean, last: boolean): string {
  const marked = run.strong || run.em || run.href !== undefined;
  let out = run.code ? codeSpan(run.text) : escape ? escapeText(run.text, marked || !last) : run.text;
  if (run.strong && run.em) out = `**_${out}_**`;
  else if (run.strong) out = `**${out}**`;
  else if (run.em) out = `*${out}*`;
  return run.href === undefined ? out : `[${out}](${encodeHref(run.href)})`;
}

const renderRuns = (runs: Run[], escape: boolean): string =>
  (escape ? spacesOutsideMarks(runs) : runs).map((r, i, all) => renderRun(r, escape, i === all.length - 1)).join('');

function readsBack(markdown: string, type: string, runs: Run[]): boolean {
  if (/^[ \t]*(?:`{3}|~{3})/m.test(markdown)) return false;
  const blocks = markdownToAdf(markdown).content as ADFRenderNode[];
  if (blocks.length !== 1 || blocks[0].type !== type) return false;
  const leaf = type === 'bulletList' ? childrenOf(childrenOf(blocks[0])[0])[0] : blocks[0];
  const want = runs.map((r) => ({
    ...r,
    text: r.text.replaceAll('\n', ' '),
    ...(r.href === undefined ? {} : { href: encodeHref(r.href) }),
  }));
  return JSON.stringify(toRuns(childrenOf(leaf))) === JSON.stringify(want);
}

function paragraph(nodes: ADFRenderNode[]): string {
  const runs = toRuns(nodes);
  const plain = renderRuns(runs, false);
  if (plain.trim() === '' || readsBack(plain, 'paragraph', runs)) return plain;
  return renderRuns(runs, true).replace(/^[^\S\n]*(?=\\*[-+~])|^[^\S\n]*\d+(?=\\*[.)])/gm, '$&\\');
}

function oneLine(prefix: string, type: 'heading' | 'bulletList', nodes: ADFRenderNode[]): string {
  const runs = toRuns(nodes).map((r) => ({ ...r, text: r.text.replaceAll('\n', ' ') }));
  const probe = type === 'heading' ? prefix : '- ';
  const plain = renderRuns(runs, false);
  return prefix + (readsBack(probe + plain, type, runs) ? plain : renderRuns(runs, true));
}

function list(node: ADFRenderNode, indent: string): string {
  const start = typeof node.attrs?.order === 'number' ? node.attrs.order : 1;
  return childrenOf(node)
    .map((item, i) => {
      const prefix = `${indent}${node.type === 'orderedList' ? `${start + i}.` : '-'} `;
      const children = childrenOf(item);
      const lead = children[0]?.type === 'paragraph' ? children[0] : undefined;
      return children.slice(lead ? 1 : 0).reduce((out, child) => {
        const nested = child.type === 'bulletList' || child.type === 'orderedList';
        const text = nested ? list(child, `${indent}  `) : block(child);
        return text === '' ? out : `${out}${nested ? '\n' : '\n\n'}${text}`;
      }, oneLine(prefix, 'bulletList', lead ? childrenOf(lead) : []));
    })
    .join('\n');
}

function cell(node: ADFRenderNode): string {
  const children = childrenOf(node);
  return children.every((c) => c.type === 'paragraph')
    ? children.map((c) => paragraph(childrenOf(c))).join(' ')
    : adfToPlainText(node);
}

function block(node: ADFRenderNode): string {
  const children = childrenOf(node);
  switch (node.type) {
    case 'heading':
      return children.length === 0 ? '' : oneLine(`${'#'.repeat(Number(node.attrs?.level ?? 1))} `, 'heading', children);
    case 'codeBlock': {
      const text = children.map(inlineText).join('');
      const fence = '`'.repeat(Math.max(3, longestTicks(text) + 1));
      return `${fence}${typeof node.attrs?.language === 'string' ? node.attrs.language : ''}\n${text}\n${fence}`;
    }
    case 'bulletList':
    case 'orderedList':
      return list(node, '');
    case 'table':
      return children.map((row) => childrenOf(row).map(cell).join(' | ')).join('\n');
  }
  if (INLINE_TYPES.has(node.type)) return paragraph([node]);
  if (children.every((c) => INLINE_TYPES.has(c.type))) return paragraph(children);
  return blocks(children);
}

const blocks = (nodes: ADFRenderNode[]): string => nodes.map(block).filter((b) => b.trim() !== '').join('\n\n');

export function adfToMarkdown(doc: ADFDocument | null | undefined): string {
  return doc && typeof doc === 'object' ? blocks(childrenOf(doc)) : '';
}
