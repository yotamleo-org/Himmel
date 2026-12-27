// A ticket whose thing should run closes only with what calls it and the output of
// one real run (decision 2545). Sure sign: a "Runs:" line in the ticket text.
import type { request } from '../client.js';
import { adfToPlainText, type ADFDocument } from '../adf-render.js';
import { fetchAllComments } from './comments.js';

export class RunsRefused extends Error {}

const line = (name: string): RegExp => new RegExp(`^[ \\t]*(?:(?:[-*]|\\d+\\.)[ \\t]+)?${name}:`, 'im');
const value = (name: string): RegExp =>
  new RegExp(`${line(name).source}[ \\t]*(?:\\n[ \\t]*)?(?!(?:(?:[-*]|\\d+\\.)[ \\t]+)?(?:Runs|Called by|Real run):)\\S`, 'im');

const blocks = (doc: ADFDocument | null | undefined): string =>
  (doc?.content ?? [])
    .map((node, i) => `${i === 0 ? '' : node.type === 'codeBlock' ? '\n' : '\n\n'}${adfToPlainText(node)}`)
    .join('');

const RUNS = /^[ \t]*(?:(?:[-*]|\d+\.)[ \t]+)?Runs:[ \t]*(?!(?:no|none|nothing|n\/a)[ \t.]*$)\S/im;
const SCRIPT = /(?:scripts|hooks)\/(?:[\w.-]+\/)*(?!test-)[\w-]+\.(?:sh|mjs|cjs|js|ts|py)\b/;

export function runsVerdict(key: string, description: string, comments: string[]): { refuse?: string; note?: string } {
  if (!RUNS.test(description)) {
    const named = SCRIPT.exec(description)?.[0];
    return named && !line('Runs').test(description)
      ? { note: `NOTE ${key} names ${named}. If it should run, add a "Runs:" line, then "Called by:" and "Real run:". Not refused.` }
      : {};
  }
  const texts = [description, ...comments];
  const missing = ['Called by', 'Real run'].filter((n) => !texts.some((t) => value(n).test(t)));
  return missing.length === 0
    ? {}
    : { refuse: `${key} stays open: its "Runs:" line says it should run, and it has no ${missing.map((n) => `"${n}:"`).join(' and no ')} line. Add it in a comment (what calls it; the output of one real run), with its value on the same line or in a code block right below. The transition was not sent.` };
}

export async function runsCheck(key: string, toDone: boolean, already: boolean, req: typeof request): Promise<void> {
  if (!toDone || already) return;
  let description: string;
  try {
    const issue = await req<{ fields: { description?: ADFDocument | null } }>('GET', `/issue/${key}?fields=description`);
    description = blocks(issue.fields.description);
  } catch (e) {
    console.error(`NOTE ${key}: the "Runs:" check could not read the ticket (${(e as Error).message.split('\n')[0]}). Not refused.`);
    return;
  }
  let verdict = runsVerdict(key, description, []);
  if (verdict.refuse) {
    try {
      const comments = (await fetchAllComments(key, req)).map((c) => blocks(c.body));
      verdict = runsVerdict(key, description, comments);
    } catch {
      throw new RunsRefused(`${key} stays open: could not read comments to verify the evidence for "Runs:". Retry the transition.`);
    }
  }
  if (verdict.refuse) throw new RunsRefused(verdict.refuse);
  if (verdict.note) console.error(verdict.note);
}
