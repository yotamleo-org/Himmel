import { SECTIONS } from '../../../marketplace/plugins/himmel-ops/scripts/ticket-policy.mjs';

export interface AdfDoc {
  type: 'doc';
  version: 1;
  content: AdfBlock[];
}

type InlineNode = { type: 'text'; text: string; marks?: Mark[] };
type Mark =
  | { type: 'strong' }
  | { type: 'em' }
  | { type: 'code' }
  | { type: 'link'; attrs: { href: string } };

type AdfBlock =
  | { type: 'paragraph'; content: InlineNode[] }
  | { type: 'heading'; attrs: { level: 1 | 2 | 3 | 4 | 5 | 6 }; content: InlineNode[] }
  | { type: 'codeBlock'; attrs: { language?: string }; content: [{ type: 'text'; text: string }] }
  | { type: 'bulletList'; content: ListItem[] }
  | { type: 'orderedList'; attrs?: { order: number }; content: ListItem[] };

type ListItem = {
  type: 'listItem';
  content: [{ type: 'paragraph'; content: InlineNode[] }];
};

const W = '\\p{L}\\p{N}';
const INLINE_RE = new RegExp(
  '(\\*\\*[^*]+\\*\\*' +
    `|(?<![${W}_])__(?:[^_]|(?<=[${W}])_(?=[${W}]))+__(?![${W}_])` +
    '|(?<!`)(?<ticks>`+)(?!`)[^]+?(?<!`)\\k<ticks>(?!`)|\\[(?<linked>`+)(?!`)[^]+?(?<!`)\\k<linked>\\]\\([^)]+\\)|\\[[^\\]]+\\]\\([^)]+\\)|\\*[^*]+\\*' +
    `|(?<![${W}_])_(?:[^_]|(?<=[${W}])_(?=[${W}]))+_(?![${W}_]))`,
  'gu',
);

const ESCAPABLE = '*_`[]#';
const HELD_FIRST = 0xfdd0;

function holdEscapes(text: string): string {
  return text.replace(
    /(`+)(?!`)[^]+?(?<!`)\1(?!`)|`+|((?:\\\\)*)\\([*_`[\]#])|((?:\\\\)+)(?=[*_`[\]#])/g,
    (all: string, _ticks: string, odd: string | undefined, ch: string, even: string | undefined) => {
      if (even !== undefined) return even.slice(even.length / 2);
      if (odd === undefined) return all;
      return odd.slice(odd.length / 2) + String.fromCharCode(HELD_FIRST + ESCAPABLE.indexOf(ch));
    },
  );
}

const releaseEscapes = (text: string): string =>
  text.replace(/[\ufdd0-\ufdd5]/g, (c) => ESCAPABLE[c.charCodeAt(0) - HELD_FIRST]!);

const unescapeLineStart = (line: string): string => line.replace(/^(\s*)\\(?=\\*[-+~])|^(\s*\d+)\\(?=\\*[.)])/, '$1$2');

export const needsTickPad = (code: string): boolean => /^ *`|` *$/.test(code);

function markedNode(tok: string, outer: Mark[]): InlineNode {
  if (tok.startsWith('`')) {
    const ticks = /^`+/.exec(tok)![0].length;
    const code = tok.slice(ticks, -ticks);
    const text = /^ [^]* $/.test(code) && needsTickPad(code) ? code.slice(1, -1) : code;
    return { type: 'text', text: releaseEscapes(text), marks: [...outer.filter((m) => m.type === 'link'), { type: 'code' }] };
  }
  const link = /^\[((`+)(?!`)[^]+?(?<!`)\2|[^\]]+)\]\(([^)]+)\)$/.exec(tok);
  const width = tok.startsWith('**') || tok.startsWith('__') ? 2 : 1;
  const inner = link ? link[1] : tok.slice(width, -width);
  const mark: Mark = link
    ? { type: 'link', attrs: { href: releaseEscapes(link[3]) } }
    : { type: width === 2 ? 'strong' : 'em' };
  const marks = [...outer, mark];
  const [nested] = inner.matchAll(INLINE_RE);
  if (nested?.[0] === inner) {
    const node = markedNode(inner, marks);
    const types = node.marks!.map((m) => m.type);
    if (new Set(types).size === types.length) return node;
  }
  return { type: 'text', text: releaseEscapes(inner), marks };
}

/**
 * Convert inline markdown markup (bold, italic, code, link) into ADF inline nodes.
 *
 * KNOWN LIMITATIONS:
 * - No multi-line marks: a mark must open and close on the same line. (The wider
 *   markdown parser flattens paragraphs first, so a line-broken mark in markdown
 *   source becomes a single line here and IS supported.)
 */
function parseInline(source: string): InlineNode[] {
  const text = holdEscapes(source);
  const out: InlineNode[] = [];
  let lastIdx = 0;
  for (const m of text.matchAll(INLINE_RE)) {
    if (m.index! > lastIdx) {
      out.push({ type: 'text', text: releaseEscapes(text.slice(lastIdx, m.index)) });
    }
    out.push(markedNode(m[0], []));
    lastIdx = m.index! + m[0].length;
  }
  if (lastIdx < text.length) {
    out.push({ type: 'text', text: releaseEscapes(text.slice(lastIdx)) });
  }
  return out.length ? out : [{ type: 'text', text: releaseEscapes(text) }];
}

const FENCE_LINE = /^ {0,3}(`{3,}|~{3,})(.*)$/;
const HEADING_LINE = /^ {0,3}(#{1,6})[ \t]+(.+?)[ \t]*$/;

function fenceOpen(line: string): { marker: string; info: string } | undefined {
  const fm = FENCE_LINE.exec(line);
  if (!fm || (fm[1][0] === '`' && fm[2].includes('`'))) return undefined;
  return { marker: fm[1], info: fm[2].trim() };
}

function closesFence(line: string, marker: string): boolean {
  const fm = FENCE_LINE.exec(line);
  return !!fm && fm[1][0] === marker[0] && fm[1].length >= marker.length && fm[2].trim() === '';
}

const isSectionLine = (line: string): boolean => {
  const w = line.trim().replace(/:\s*$/, '').toLowerCase();
  return SECTIONS.some((s) => s.toLowerCase() === w);
};

const isEvidenceLine = (line: string): boolean => /^\s*[*_`]*(?:Runs|Called by|Real run)[*_`]*:/i.test(line);

export function markdownToAdf(md: string): AdfDoc {
  const lines = md.split('\n');
  const blocks: AdfBlock[] = [];
  let i = 0;

  while (i < lines.length) {
    const line = lines[i];

    if (!line.trim()) {
      i++;
      continue;
    }

    const open = fenceOpen(line);
    if (open) {
      const lang = open.info.split(/\s+/)[0] || undefined;
      const codeLines: string[] = [];
      i++;
      while (i < lines.length && !closesFence(lines[i], open.marker)) {
        codeLines.push(lines[i]);
        i++;
      }
      if (i >= lines.length) {
        process.stderr.write('jira: warning — unclosed code fence in markdown input (treating remainder as code)\n');
      } else {
        i++;
      }
      blocks.push({
        type: 'codeBlock',
        attrs: lang ? { language: lang } : {},
        content: [{ type: 'text', text: codeLines.join('\n') }],
      });
      continue;
    }

    const hMatch = HEADING_LINE.exec(line);
    if (hMatch) {
      const level = hMatch[1].length as 1 | 2 | 3 | 4 | 5 | 6;
      const text = hMatch[2].replace(/(?:^|[ \t]+)#+$/, '');
      blocks.push({
        type: 'heading',
        attrs: { level },
        content: text ? parseInline(text) : [],
      });
      i++;
      continue;
    }

    if (/^\s*[-*+]\s+/.test(line)) {
      const items: ListItem[] = [];
      while (i < lines.length && /^\s*[-*+]\s+/.test(lines[i])) {
        items.push({
          type: 'listItem',
          content: [
            { type: 'paragraph', content: parseInline(lines[i].replace(/^\s*[-*+]\s+/, '')) },
          ],
        });
        i++;
      }
      blocks.push({ type: 'bulletList', content: items });
      continue;
    }

    if (/^\s*\d+[.)]\s+/.test(line)) {
      const order = parseInt(line.trim(), 10);
      const items: ListItem[] = [];
      while (i < lines.length && /^\s*\d+[.)]\s+/.test(lines[i])) {
        items.push({
          type: 'listItem',
          content: [
            { type: 'paragraph', content: parseInline(lines[i].replace(/^\s*\d+[.)]\s+/, '')) },
          ],
        });
        i++;
      }
      blocks.push({ type: 'orderedList', ...(order === 1 ? {} : { attrs: { order } }), content: items });
      continue;
    }

    if (isSectionLine(line)) {
      blocks.push({ type: 'heading', attrs: { level: 2 }, content: parseInline(line.trim().replace(/:\s*$/, '')) });
      i++;
      continue;
    }

    const paraLines: string[] = [line];
    i++;
    while (
      i < lines.length &&
      lines[i].trim() &&
      !fenceOpen(lines[i]) &&
      !isSectionLine(lines[i]) &&
      !isEvidenceLine(lines[i]) &&
      !/^( {0,3}#{1,6}[ \t]|\s*[-*+]\s|\s*\d+[.)]\s)/.test(lines[i])
    ) {
      paraLines.push(lines[i]);
      i++;
    }
    blocks.push({ type: 'paragraph', content: parseInline(paraLines.map(unescapeLineStart).join(' ')) });
  }

  return { type: 'doc', version: 1, content: blocks };
}
