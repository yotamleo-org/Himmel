// The chief's ranked Markdown tables. Decode without the display importer's truncation.
import { StateDbError } from './reducers.mjs';

export const places = ['front', 'behind', 'parked', 'dropped'];
const headings = ['In front', 'Behind', 'Parked lines', 'Dropped lines'];
const columns = {
  '#': 'rank', What: 'what', Tickets: 'tickets', State: 'sentence', Owner: 'owner', 'Runs or waits': 'runs',
  Since: 'since', 'In front since': 'since', Id: 'id', Reason: 'why', Branch: 'branch', Updated: 'sentence_at',
};
const fail = (why) => { throw new StateDbError('bad-body', 'chief order: ' + why); };
const cells = (s) => {
  if (!s.endsWith('|')) fail('unfinished table row');
  return s.split(/(?<!\\)\|/).slice(1, -1).map((v) => v.trim().replaceAll('\\|', '|'));
};

function table(rows, place, owner) {
  const keys = cells(rows[0]).map((v) => columns[v.replace(/^State,.*/, 'State')]);
  const rule = cells(rows[1] ?? '');
  if (!keys.includes('what') || keys.some((k) => typeof k !== 'string') || new Set(keys).size !== keys.length ||
      rule.length !== keys.length || rule.some((v) => !/^:?-+:?$/.test(v))) fail('unknown or incomplete table');
  return rows.slice(2).map((s, i) => {
    const values = cells(s);
    if (values.length !== keys.length) fail('wrong column count');
    const line = { place, rank: i + 1 };
    for (const [j, key] of keys.entries()) {
      if (key === 'rank') {
        if (values[j] !== String(i + 1)) fail('rank differs from row number');
      } else if (values[j]) line[key] = values[j];
    }
    line.owner ??= owner;
    line.why ??= 'imported from the chief order';
    if (!line.what || !line.owner || (line.id && owner)) fail('expected a title, an owner and no previous import');
    if (Object.values(line).join('').length > 1000 && owner) fail('line exceeds the row text limit');
    return line;
  });
}

export function parseOrder(text, owner) {
  const eol = text.includes('\r\n') ? '\r\n' : '\n', doc = text.split(eol);
  const blocks = new Map(), lines = [];
  for (let i = 0; i < doc.length; i++) {
    const title = /^#+\s+(.+)/.exec(doc[i])?.[1];
    if (!title) continue;
    const place = places[headings.findIndex((h) => title === h || title.startsWith(h + ',') || title.startsWith(h + ' ('))];
    if (!place) continue;
    let start = i + 1;
    while (doc[start] === '') start++;
    let end = start;
    while (doc[end]?.startsWith('|')) end++;
    if (blocks.has(place) || start === end) fail('missing or repeated table for ' + place);
    for (let n = end; n < doc.length && !doc[n].startsWith('#'); n++) {
      if (doc[n].trim()) fail('unexpected text after ' + place);
    }
    blocks.set(place, { start, end });
    lines.push(...table(doc.slice(start, end), place, owner));
  }
  if (!blocks.has('front') || !blocks.has('behind') || !lines.length) fail('need both ranked tables and at least one line');
  if (lines.filter((l) => l.place === 'front').length > 5) fail('too many front lines for the line writer');
  const render = (next) => {
    const copy = [...doc];
    for (const [place, { start, end }] of [...blocks].reverse()) {
      const replacement = printTable(next, place);
      for (const p of places.slice(2)) {
        const after = p === 'dropped' && blocks.has('parked') ? 'parked' : 'behind';
        if (place !== after) continue;
        if (!blocks.has(p) && next.some((l) => l.place === p)) replacement.push('', '### ' + headings[places.indexOf(p)], ...printTable(next, p));
      }
      copy.splice(start, end - start, ...replacement);
    }
    return copy.join(eol);
  };
  return { lines, render };
}

function printTable(lines, place) {
  const titles = Object.keys(columns).filter((t) => t !== 'Since');
  const row = (values) => '| ' + values.map((v) => String(v ?? '').replaceAll('|', '\\|')).join(' | ') + ' |';
  return [row(titles), row(titles.map(() => '---')), ...lines.filter((l) => l.place === place).map((l) => row(titles.map((t) => l[columns[t]])))];
}
