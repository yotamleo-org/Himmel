// scripts/where-are-we/provision.mjs — L3 orchestrator-seam CLI.
import { isMain } from '../lib/is-main.mjs';
import { readRecords } from './lib/ledger.mjs';
import { appendRecords, compactLedger } from './lib/append.mjs';
import { fold } from './lib/fold.mjs';
import { renderSlice, buildEmitRecord } from './lib/provision.mjs';
import { sliceFromIndex } from './lib/slice-index.mjs';
import { UsageError } from './lib/errors.mjs';

const HELP = `Read or write one ticket's record in the where-are-we ledger.

Usage: provision.mjs slice --ledger <file> --for <KEY> [--index <file>]
         print the ticket's slice, empty when there is none. --index keeps a cache, so that a later run reads only
         what was added; the first run, a replaced ledger or an unusable index reads the whole ledger
       provision.mjs emit --ledger <file> --key <KEY> [fields]
         append one record. Fields: --next-action <text>, --blockers <a;b>, --awaiting <a;b>,
         --clear-next, --clear-blockers, --clear-awaiting
       provision.mjs compact --ledger <file>
         drop the records no slice reads any more

Exit: 0 done, 1 an error.`;

function parseList(s) {
  return String(s).split(';').map((x) => x.trim()).filter((x) => x.length > 0);
}

export function parseArgs(argv) {
  const a = {
    verb: argv[0], ledger: null, key: null, now: null, index: null,
    next_action: null, blockers: null, awaiting_operator: null,
    clearNext: false, clearBlockers: false, clearAwaiting: false,
  };
  for (let i = 1; i < argv.length; i++) {
    const t = argv[i];
    if (t === '--ledger') a.ledger = argv[++i];
    else if (t === '--for' || t === '--key') a.key = argv[++i];
    else if (t === '--now') a.now = argv[++i];
    else if (t === '--index') a.index = argv[++i];
    else if (t === '--next-action') a.next_action = argv[++i];
    else if (t === '--blockers') a.blockers = parseList(argv[++i]);
    else if (t === '--awaiting') a.awaiting_operator = parseList(argv[++i]);
    else if (t === '--clear-next') a.clearNext = true;
    else if (t === '--clear-blockers') a.clearBlockers = true;
    else if (t === '--clear-awaiting') a.clearAwaiting = true;
  }
  return a;
}

export function main(argv, deps = { readRecords, appendRecords, compactLedger }) {
  const read = deps.readRecords ?? readRecords;
  const append = deps.appendRecords ?? appendRecords;
  const compact = deps.compactLedger ?? compactLedger;
  const a = parseArgs(argv);
  const now = a.now ?? new Date().toISOString();
  if (a.verb === '-h' || a.verb === '--help') return HELP;

  if (a.verb === 'slice') {
    if (!a.key) throw new UsageError('slice: --for <KEY> is required');
    if (!a.ledger) throw new UsageError('slice: --ledger <path> is required');
    if (a.index) {
      try {
        const indexed = sliceFromIndex(a.ledger, a.index, a.key);
        if (indexed) return indexed.out;
      } catch { }
    }
    let records;
    try { records = read(a.ledger); }
    catch { return ''; }
    return renderSlice(fold(records), a.key);
  }

  if (a.verb === 'emit') {
    if (!a.ledger) throw new UsageError('emit: --ledger <path> is required');
    const rec = buildEmitRecord(a, now);
    const r = append(a.ledger, [rec]);
    return `appended=${r.appended} dropped=${r.dropped}`;
  }

  if (a.verb === 'compact') {
    if (!a.ledger) throw new UsageError('compact: --ledger <path> is required');
    const r = compact(a.ledger);
    return `kept=${r.kept} dropped=${r.dropped}`;
  }

  throw new UsageError(`unknown verb: ${a.verb ?? '(none)'} (expected 'slice', 'emit' or 'compact')`);
}

if (isMain(import.meta.url)) {
  try {
    const out = main(process.argv.slice(2));
    process.stdout.write(out.endsWith('\n') || out === '' ? out : out + '\n');
  } catch (e) {
    process.stderr.write((e instanceof UsageError ? e.message : (e.stack || String(e))) + '\n');
    process.exit(1);
  }
}
