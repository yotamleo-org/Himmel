// ADF → plain text renderer.

export interface ADFRenderNode {
  type: string;
  text?: string;
  content?: ADFRenderNode[];
  attrs?: Record<string, unknown>;
  marks?: Array<{ type: string; attrs?: Record<string, unknown> }>;
}

export interface ADFDocument {
  type: 'doc';
  version?: number;
  content?: ADFRenderNode[];
}

const BLOCK_TYPES = new Set([
  'paragraph',
  'heading',
  'blockquote',
  'codeBlock',
  'rule',
  'listItem',
  'tableRow',
]);

export function adfToPlainText(
  doc: ADFDocument | ADFRenderNode | null | undefined,
): string {
  if (!doc) return '';
  if (doc.type === 'doc' && Array.isArray(doc.content)) {
    return doc.content.map((n) => walk(n)).join('\n').trim();
  }
  return walk(doc as ADFRenderNode).trim();
}

function walk(node: ADFRenderNode | null | undefined, listMarker?: string): string {
  if (!node || typeof node !== 'object') return '';

  if (node.type === 'text') {
    return typeof node.text === 'string' ? node.text : '';
  }
  if (node.type === 'hardBreak') return '\n';

  if (node.type === 'mention') {
    const attrs = node.attrs as
      | { text?: string; displayName?: string; id?: string }
      | undefined;
    if (attrs?.text) return attrs.text;
    if (attrs?.displayName) return `@${attrs.displayName}`;
    if (attrs?.id) return `@user:${attrs.id}`;
    return '@unknown';
  }
  if (node.type === 'emoji') {
    const attrs = node.attrs as { shortName?: string; text?: string } | undefined;
    if (attrs?.shortName) return `:${attrs.shortName}:`;
    if (attrs?.text) return attrs.text;
    return '';
  }

  if (node.type === 'bulletList' && Array.isArray(node.content)) {
    return node.content.map((c) => walk(c, '- ')).join('\n');
  }
  if (node.type === 'orderedList' && Array.isArray(node.content)) {
    return node.content.map((c, i) => walk(c, `${i + 1}. `)).join('\n');
  }

  if (node.type === 'table' && Array.isArray(node.content)) {
    return node.content.map((row) => walk(row)).join('\n');
  }
  if (node.type === 'tableRow' && Array.isArray(node.content)) {
    return node.content.map((cell) => walk(cell)).join(' | ');
  }

  const inner = Array.isArray(node.content)
    ? node.content.map((c) => walk(c)).join('')
    : '';
  const prefix = listMarker ?? '';
  if (BLOCK_TYPES.has(node.type)) {
    return prefix + inner;
  }
  return inner;
}
