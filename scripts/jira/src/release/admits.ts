import type { Admission } from '../commands/admissions-ledger.js';

const KEY = /^[A-Z][A-Z0-9]*-\d+$/;

export const admits = (row: Admission | undefined, kinds?: ReadonlySet<string>): boolean =>
  row !== undefined && row.kind !== 'deferral' && row.kind !== 'rm-remove' && KEY.test(row.key)
  && (kinds === undefined || (row.kind !== undefined && kinds.has(row.kind)));
