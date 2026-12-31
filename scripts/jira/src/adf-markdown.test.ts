import { describe, expect, it, vi } from 'vitest';
import { adfToMarkdown } from './adf-markdown.js';
import type { ADFDocument, ADFRenderNode } from './adf-render.js';
import { markdownToAdf } from './adf.js';

type Mark = 'strong' | 'em' | 'code' | 'link';
const HREF = 'https://example.invalid/a_b_c';
const text = (value: string, ...marks: Mark[]): ADFRenderNode => ({
  type: 'text',
  text: value,
  ...(marks.length ? { marks: marks.map((type) => (type === 'link' ? { type, attrs: { href: HREF } } : { type })) } : {}),
});
const paragraph = (...content: ADFRenderNode[]): ADFRenderNode => ({ type: 'paragraph', content });
const item = (...content: ADFRenderNode[]): ADFRenderNode => ({ type: 'listItem', content });
const doc = (...content: ADFRenderNode[]): ADFDocument => ({ type: 'doc', version: 1, content });
const back = (d: ADFDocument) => markdownToAdf(adfToMarkdown(d));

describe('a description read as markdown and parsed again is the same ADF', () => {
  it.each<[string, ADFRenderNode[]]>([
    ['identifiers', [paragraph(text('chain_merge_plan calls _private_ and __init__'))]],
    ['literal emphasis characters', [paragraph(text('a * b * c, **not bold**, *not italic*'))]],
    ['literal backticks and brackets', [paragraph(text('a `tick` and [label](target)'))]],
    ['a literal backslash before a special character', [paragraph(text('C:\\_work\\*.log \\\\server\\share'))]],
    ['a backslash right before a mark', [paragraph(text('dir\\'), text('x_y', 'code'), text(' end'))]],
    ['inline code', [paragraph(text('run '), text('chain_merge_plan --x *', 'code'), text(' now'))]],
    ['inline code that holds backticks', [paragraph(text('`a` ``b``', 'code'), text(' and '), text(' `| ', 'code'))]],
    ['inline code that holds a backslash', [paragraph(text('a\\_b\\\\*', 'code'))]],
    ['marks inside a word', [paragraph(text('a'), text('b', 'em'), text('c'), text('d', 'strong'))]],
    ['bold and italic together', [paragraph(text('both', 'strong', 'em'))]],
    ['a special character in a mark', [paragraph(text('a*b', 'strong'), text(' '), text('_c', 'em'))]],
    ['links', [paragraph(text('see '), text('the_docs ]', 'link'), text(' '), text('arr[0]', 'link', 'code'))]],
    ['a linked bold word', [paragraph(text('word', 'link', 'strong'))]],
    ['a paragraph that looks like a bullet', [paragraph(text('- not a list'))]],
    ['a paragraph that looks like a numbered item', [paragraph(text('1. not a list'))]],
    ['a paragraph that looks like a heading', [paragraph(text('# not a heading'))]],
    ['a paragraph that looks like a fence', [paragraph(text('``` not a fence'))]],
    ['a heading that ends in a hash', [{ type: 'heading', attrs: { level: 3 }, content: [text('Issue #')] }]],
    ['two paragraphs', [paragraph(text('one')), paragraph(text('two'))]],
    ['two lists in a row', [
      { type: 'bulletList', content: [item(paragraph(text('one')))] },
      { type: 'bulletList', content: [item(paragraph(text('two_a', 'code')))] },
    ]],
    ['a numbered list', [{ type: 'orderedList', content: [item(paragraph(text('_a_'))), item(paragraph(text('b', 'code')))] }]],
    ['a numbered list that starts at 5', [{ type: 'orderedList', attrs: { order: 5 }, content: [item(paragraph(text('a'))), item(paragraph(text('b')))] }]],
    ['a code block that holds a fence', [{ type: 'codeBlock', attrs: { language: 'md' }, content: [text('```\na_b *c*\n```')] }]],
  ])('%s', (_name, content) => {
    const d = doc(...content);
    expect(back(d)).toEqual(d);
  });
});

describe('the markdown stays easy to read', () => {
  it('escapes nothing in text that already reads back the same', () => {
    expect(adfToMarkdown(doc(paragraph(text('chain_merge_plan [ABC-1] PR #5 a * b'))))).toBe('chain_merge_plan [ABC-1] PR #5 a * b');
  });

  it('prints headings, code and fences as markdown', () => {
    const d = doc(
      { type: 'heading', attrs: { level: 2 }, content: [text('What')] },
      paragraph(text('Run '), text('x_y', 'code')),
      { type: 'codeBlock', attrs: { language: 'sh' }, content: [text('echo hi')] },
    );
    expect(adfToMarkdown(d)).toBe('## What\n\nRun `x_y`\n\n```sh\necho hi\n```');
  });
});

describe('nodes the markdown has no form for keep their text', () => {
  it('a nested list, a panel, a table and a card', () => {
    const d = doc(
      { type: 'bulletList', content: [item(paragraph(text('outer')), { type: 'bulletList', content: [item(paragraph(text('inner')))] })] },
      { type: 'panel', content: [paragraph(text('note'))] },
      { type: 'table', content: [{ type: 'tableRow', content: [{ type: 'tableCell', content: [paragraph(text('a_b', 'code'))] }, { type: 'tableCell', content: [paragraph(text('c'))] }] }] },
      paragraph({ type: 'inlineCard', attrs: { url: HREF } }),
    );
    expect(adfToMarkdown(d)).toBe(`- outer\n  - inner\n\nnote\n\n\`a_b\` | c\n\n${HREF}`);
  });

  it('a code block in a list item stays a code block', () => {
    const d = doc({ type: 'bulletList', content: [item(paragraph(text('step')), { type: 'codeBlock', content: [text('  a_b')] })] });
    expect(back(d).content[1]).toEqual({ type: 'codeBlock', attrs: {}, content: [{ type: 'text', text: '  a_b' }] });
  });

  it('an empty or malformed description is an empty string and prints no warning', () => {
    const stderr = vi.spyOn(process.stderr, 'write').mockImplementation(() => true);
    expect(adfToMarkdown(null)).toBe('');
    expect(adfToMarkdown(undefined)).toBe('');
    expect(adfToMarkdown({ type: 'doc', content: [null as never] })).toBe('');
    adfToMarkdown(doc(paragraph(text('``` open'))));
    expect(stderr).not.toHaveBeenCalled();
    stderr.mockRestore();
  });
});
