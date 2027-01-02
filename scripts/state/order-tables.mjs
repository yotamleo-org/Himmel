// The chief's ranked Markdown tables. Decode without the display importer's truncation.
import { StateDbError } from './reducers.mjs';

export const places = ['front', 'behind', 'parked', 'dropped'];
/** The word a chief writes in front of a line's state sentence, and the row state it stands for. */
const STAGES = { MERGING: 'running', 'BEING BUILT': 'running', WAITING: 'waiting', NOBODY: 'open' };
const STAGE = new RegExp(`^(${Object.keys(STAGES).join('|')})(?::\\s*|$)`);
export function waitOf(runs = '') {
  if (/^waits\b/i.test(runs)) return runs.replace(/^waits( for\b)?\s*/i, '');
  return /^(merged|ended|word):./.test(runs) ? runs : null;
}
export function stageOf(sentence, waits) {
  const said = sentence ?? '', m = STAGE.exec(said);
  return { stage: m?.[1].toLowerCase(), state: m ? STAGES[m[1]] : waits ? 'waiting' : 'running', next: m ? said.slice(m[0].length) : said };
}
const headings = ['In front', 'Behind', 'Parked lines', 'Dropped lines'];
const placeOf = (title) => places[headings.findIndex((h) => title === h || [',', ':', ' (', ' since '].some((s) => title.startsWith(h + s)))];
const columns = {
  '#': 'rank', What: 'what', Tickets: 'tickets', Jira: 'jira', 'On main': 'main',
  State: 'sentence', Owner: 'owner', 'Runs or waits': 'runs',
  Since: 'since', 'In front since': 'since', Id: 'id', Reason: 'why', Branch: 'branch', Updated: 'sentence_at',
};
const fail = (why) => { throw new StateDbError('bad-body', 'chief order: ' + why); };
const cells = (s) => {
  if (!s.endsWith('|')) fail('unfinished table row');
  return s.split(/(?<!\\)\|/).slice(1, -1).map((v) => v.trim().replaceAll('\\|', '|'));
};

function table(rows, place, owner, front) {
  const titles = cells(rows[0]);
  const keys = titles.map((v) => columns[v.replace(/^(State|Jira),.*/, '$1')
    .replace(/^State: next step$/, 'State').replace(/^Runs \/ waits for$/, 'Runs or waits')]);
  const rule = cells(rows[1] ?? '');
  if (!keys.includes('what') || keys.some((k) => typeof k !== 'string') || new Set(keys).size !== keys.length ||
      rule.length !== keys.length || rule.some((v) => !/^:?-+:?$/.test(v))) fail('unknown or incomplete table');
  const offset = place === 'front' ? front : 0;
  const continuous = place === 'behind' && keys.includes('rank') && rows[2] && cells(rows[2])[keys.indexOf('rank')] !== '1';
  let shown = 0;
  const lines = rows.slice(2).map((s, i) => {
    const values = cells(s);
    if (values.length !== keys.length) fail('wrong column count');
    const line = { place, rank: offset + i + 1 };
    for (const [j, key] of keys.entries()) {
      if (key === 'rank') {
        if (!/^\d+$/.test(values[j]) || Number(values[j]) <= shown) fail('rank differs: row numbers must rise');
        shown = Number(values[j]);
      } else if (values[j]) line[key] = values[j];
    }
    line.owner ??= owner;
    line.why ??= 'imported from the chief order';
    if (!line.what || !line.owner || (line.id && owner)) fail('expected a title, an owner and no previous import');
    if (Object.values(line).join('').length > 1000 && owner) fail('line exceeds the row text limit');
    return line;
  });
  return { lines, continuous, jira: titles[keys.indexOf('jira')] };
}

function checkSectionBody(doc, from, start, end, level) {
  let nested = 0;
  for (let n = from; n < doc.length; n++) {
    if (n >= start && n < end) continue;
    const head = /^(#+)\s+(.+)/.exec(doc[n]);
    if (head && head[1].length <= level) break;
    if (head && placeOf(head[2])) nested = head[1].length;
    else if (head && head[1].length <= nested) nested = 0;
    if (nested) continue;
    if (/^\s*\d+[.)]\s/.test(doc[n])) fail(`numbered point without a row at line ${n + 1}`);
    if (/(?<!\\)\|/.test(doc[n])) fail(`table row out of reach at line ${n + 1}`);
  }
}

export function parseOrder(text, owner) {
  const eol = text.includes('\r\n') ? '\r\n' : '\n', doc = text.split(eol);
  const blocks = [], seen = new Set(), lines = [];
  let front = 0;
  for (let i = 0; i < doc.length; i++) {
    const title = /^#+\s+(.+)/.exec(doc[i])?.[1];
    if (!title) continue;
    const place = placeOf(title);
    if (!place && /^(In front|Behind)\b/.test(title)) fail('unknown order heading: ' + title);
    if (!place) continue;
    let start = i + 1;
    while (start < doc.length && !/^(#+\s|\|)/.test(doc[start])) start++;
    let end = start;
    while (doc[end]?.startsWith('|')) end++;
    const level = /^#+/.exec(doc[i])[0].length;
    checkSectionBody(doc, i + 1, start, end, level);
    if (start === end) continue;
    if (seen.has(place) && place !== 'front') fail('repeated table for ' + place);
    const parsed = table(doc.slice(start, end), place, owner, front);
    if (place === 'front') front += parsed.lines.length;
    blocks.push({ place, start, end, front, continuous: parsed.continuous, jira: parsed.jira });
    seen.add(place);
    lines.push(...parsed.lines);
  }
  if (!seen.has('front') || !seen.has('behind') || !lines.length) fail('need both ranked tables and at least one line');
  const render = (next) => {
    const copy = [...doc];
    const count = next.filter((l) => l.place === 'front').length;
    for (let i = blocks.length - 1; i >= 0; i--) {
      const { place, start, end, front, continuous, jira } = blocks[i];
      let group = next.filter((l) => l.place === place);
      if (place === 'front') group = group.slice(blocks[i - 1]?.front ?? 0, blocks[i + 1]?.place === 'front' ? front : undefined);
      const replacement = printTable(group, continuous ? count : 0, jira);
      for (const p of places.slice(2)) {
        const after = p === 'dropped' && seen.has('parked') ? 'parked' : 'behind';
        if (place !== after) continue;
        const extra = next.filter((l) => l.place === p);
        if (!seen.has(p) && extra.length) replacement.push('', '### ' + headings[places.indexOf(p)], ...printTable(extra, 0, jira));
      }
      copy.splice(start, end - start, ...replacement);
    }
    return copy.join(eol);
  };
  return { lines, render };
}

function printTable(lines, offset, jira = 'Jira') {
  const titles = Object.keys(columns).filter((t) => t !== 'Since' && (!['Jira', 'On main'].includes(t) || lines.some((l) => l[columns[t]])));
  const row = (values) => '| ' + values.map((v) => String(v ?? '').replaceAll('|', '\\|')).join(' | ') + ' |';
  return [row(titles.map((t) => t === 'Jira' ? jira : t)), row(titles.map(() => '---')),
    ...lines.map((l) => row(titles.map((t) => t === '#' ? l.rank + offset : l[columns[t]])))];
}
