// scripts/cr/ledger-lines.js - the CR ledger lines a reader has to parse, found by text search.
// require(...)(file, {values, branchless, cutover}): lines in file order, a superset of the rows naming a value.
"use strict";
const fs = require("fs");

module.exports = function ledgerLines(file, { values, branchless = false, cutover = false } = {}) {
  const buf = fs.readFileSync(file);
  const whole = () => buf.toString("utf8").split("\n").filter(Boolean);
  if (!values) return whole();
  const picked = new Map();
  const endOf = (from) => { const at = buf.indexOf(10, from); return at < 0 ? buf.length : at; };
  const take = (start, end) => { picked.set(start, end); };
  const each = (needle, visit) => {
    for (let at = buf.indexOf(needle); at >= 0;) {
      const end = endOf(at);
      if (visit(buf.lastIndexOf(10, at) + 1, end) === false) return;
      at = buf.indexOf(needle, end + 1);
    }
  };
  const spellsAnyName = ["\\u", "\\/"];
  for (const value of values.filter((v) => v !== undefined)) each(JSON.stringify(value), take);
  for (const escape of spellsAnyName) each(escape, take);
  if (branchless) {
    each('"branch":""', take);
    each('"branch":null', take);
    const key = '"branch":"';
    let at = buf.indexOf(key);
    for (let start = 0; start < buf.length;) {
      const end = endOf(start);
      if (at >= 0 && at < start) at = buf.indexOf(key, start);
      if (at < 0 || at >= end) take(start, end);
      start = end + 1;
    }
  }
  const takeCutoverRows = () => {
    const auth = require("./ledger-amend-auth.js");
    if (!("amend_mac" in auth.sign({}))) return;
    let cut = false;
    each("amend_mac", (start, end) => {
      if (cut && !buf.subarray(start, end).includes("station_id")) return true;
      let row;
      try { row = JSON.parse(buf.toString("utf8", start, end)); } catch { return true; }
      if (!row || row.kind !== "amend" || !("amend_mac" in row)) return true;
      if (!cut) { cut = true; take(start, end); }
      if (!("station_id" in row) || !auth.isSignedAmend(row)) return true;
      take(start, end);
      return false;
    });
  };
  if (cutover) {
    try { takeCutoverRows(); } catch { return whole(); }
  }
  return [...picked].sort((a, b) => a[0] - b[0]).map(([start, end]) => buf.toString("utf8", start, end)).filter(Boolean);
};
