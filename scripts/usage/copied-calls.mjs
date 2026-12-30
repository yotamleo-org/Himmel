// scripts/usage/copied-calls.mjs - the one rule for a call that stands in several session files, for the collector, correct-copies.mjs and reread-report.sh.
//   isCopied(record): the record is marked as a copy. madeFirst(a, b): of two files that hold a call, does a come before b?
export const isCopied = (record) => Boolean(record.forkedFrom);
export const callRank = ({ copy, sub, first, born, path }) => [copy, sub, first, born, path];
export const madeFirst = (a, b) => { const i = a.findIndex((v, n) => v !== b[n]); return i >= 0 && a[i] < b[i]; };
