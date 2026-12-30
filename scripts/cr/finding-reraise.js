'use strict';

const fs = require('fs');
const path = require('path');
const { findingFingerprint } = require('./finding-fingerprint');

const e = process.env;
const sep = String.fromCharCode(28);
const keySep = String.fromCharCode(31);
const artifact = 'diff';
const perspective = 'off';

function findingKey(head, id, rowArtifact, rowPerspective) {
  return [head, id, rowArtifact || 'diff', rowPerspective || 'off'].join(keySep);
}

function dispositionKey(row) {
  return [row.branch, row.fingerprint, row.artifact || 'diff', row.perspective || 'off'].join(keySep);
}

function validRound(value) {
  return /^[1-9][0-9]*$/.test(String(value == null ? '' : value));
}

function severityRank(value) {
  return { sug: 1, imp: 2, crit: 3 }[String(value || '')] || 0;
}

function validDeferred(row) {
  return row.verdict === 'deferred' &&
    /^[A-Z][A-Z0-9]*-[0-9]+$/.test(String(row.deferred_to || '')) &&
    Boolean(String(row.reason || '').trim());
}

let ledgerRows = [];
try {
  ledgerRows = fs.existsSync(e.CR_LEDGER)
    ? fs.readFileSync(e.CR_LEDGER, 'utf8').split('\n').filter(Boolean).map(JSON.parse)
    : [];
} catch (err) {
  process.stderr.write(`finding-reraise: cannot read ledger: ${err.message}\n`);
  process.exit(2);
}

const states = new Map();
const latest = new Map();
const firstSeen = new Map();
for (const row of ledgerRows) {
  if (row.kind === 'finding') {
    const state = { ...row };
    const sourceKey = findingKey(row.head, row.finding_id, row.artifact, row.perspective);
    states.set(sourceKey, state);
    if (state.fingerprint && validRound(state.round)) {
      const seenKey = dispositionKey(state);
      const seen = firstSeen.get(seenKey);
      if (seen === undefined || Number(state.round) < seen) firstSeen.set(seenKey, Number(state.round));
    }
    if (state.fingerprint && state.verdict) {
      const key = dispositionKey(state);
      const previous = latest.get(key);
      const event = { ...state, _sourceKey: sourceKey };
      const previousRound = previous && (previous.disposition_round || previous.round);
      const inherited = Boolean(previous && validRound(state.disposition_round) &&
        String(previousRound) === String(state.disposition_round));
      if (!event.disposition_severity) {
        event.disposition_severity = inherited
          ? (previous.disposition_severity || previous.severity)
          : state.severity;
      }
      if (inherited) event._originKey = previous._originKey || previous._sourceKey;
      latest.set(key, event);
    }
    continue;
  }
  if (row.kind !== 'amend' || !row.set || typeof row.set !== 'object') continue;
  const targetKey = findingKey(row.target_head, row.finding_id, row.artifact, row.perspective);
  const target = states.get(targetKey);
  if (!target) continue;

  const oldFile = target.file;
  const oldFingerprint = target.fingerprint;
  const oldDispositionKey = oldFingerprint ? dispositionKey(target) : '';
  Object.assign(target, row.set);

  const fileChanged = Object.prototype.hasOwnProperty.call(row.set, 'file') && target.file !== oldFile;
  if (fileChanged) {
    if (oldDispositionKey) {
      latest.set(oldDispositionKey, {
        ...target,
        fingerprint: oldFingerprint,
        verdict: 'identity-changed',
        _sourceKey: targetKey,
      });
    }
    target.fingerprint = '';
    continue;
  }

  if (Object.prototype.hasOwnProperty.call(row.set, 'verdict') && target.fingerprint && target.verdict) {
    const event = { ...target, disposition_severity: target.severity, _sourceKey: targetKey };
    if (validRound(row.disposition_round)) event.disposition_round = Number(row.disposition_round);
    else if (validRound(target.round)) event.disposition_round = Number(target.round);
    latest.set(dispositionKey(event), event);
    continue;
  }

  if (target.fingerprint &&
      (Object.prototype.hasOwnProperty.call(row.set, 'reason') ||
       Object.prototype.hasOwnProperty.call(row.set, 'deferred_to') ||
       Object.prototype.hasOwnProperty.call(row.set, 'severity'))) {
    const key = dispositionKey(target);
    const current = latest.get(key);
    const isCurrent = Boolean(current && current._sourceKey === targetKey);
    const isOrigin = Boolean(current && !isCurrent && current._originKey === targetKey);
    if (isCurrent || isOrigin) {
      if (Object.prototype.hasOwnProperty.call(row.set, 'reason')) current.reason = target.reason;
      if (Object.prototype.hasOwnProperty.call(row.set, 'deferred_to')) current.deferred_to = target.deferred_to;
      if (Object.prototype.hasOwnProperty.call(row.set, 'severity')) {
        if (isCurrent) current.severity = target.severity;
        current.disposition_severity = target.severity;
      }
    }
  }
}

function atReviewHead(head) {
  return typeof head === 'string' && /^[a-f0-9]{7,64}$/i.test(head) &&
    e.REVIEW_HEAD.toLowerCase().startsWith(head.toLowerCase());
}

const occupied = new Map();
for (const row of ledgerRows) {
  if (row.kind !== 'finding' || (row.artifact || 'diff') !== artifact ||
      (row.perspective || 'off') !== perspective) continue;
  const state = states.get(findingKey(row.head, row.finding_id, artifact, perspective));
  if (!atReviewHead(row.head) && !atReviewHead(state.head)) continue;
  occupied.set(row.finding_id, row);
}

function panelId(model, original, severity, file, line, fingerprint) {
  let id = original;
  for (let pass = 2; occupied.has(id); pass++) {
    const row = occupied.get(id);
    if (row.branch === e.REVIEW_BRANCH && row.model === model &&
        String(row.round || '') === (e.CR_REVIEW_ROUND || '') &&
        row.severity === severity && row.file === file && String(row.line) === line &&
        row.fingerprint === fingerprint) break;
    id = `${model}-pass${pass}-${original.slice(model.length + 1)}`;
  }
  return id;
}

const active = { crit: [], imp: [], sug: [] };
const reraises = [];
const enriched = [];
const input = fs.readFileSync(0, 'utf8').split('\n').filter(Boolean);
for (const line of input) {
  const parts = line.split(sep);
  const [model, original, severity, file, lineNumber] = parts;
  if (!original) continue;
  const bullet = parts.slice(5).join(sep);
  const fingerprint = findingFingerprint(model, file, bullet);
  const id = panelId(model, original, severity, file, lineNumber, fingerprint);
  const text = id === original ? bullet : bullet.replace(/^- \[[^\]]+\]:/, () => `- [${id}]:`);
  const priorKey = fingerprint
    ? [e.REVIEW_BRANCH, fingerprint, artifact, perspective].join(keySep)
    : '';
  const prior = priorKey ? latest.get(priorKey) : null;
  const sourceRound = prior && (prior.disposition_round || prior.round);
  const firstSeenRound = priorKey ? firstSeen.get(priorKey) : undefined;
  const dispositionSeverity = prior && (prior.disposition_severity || prior.severity);
  const currentSeverityRank = severityRank(severity);
  const dispositionSeverityRank = severityRank(dispositionSeverity);
  const suppress = Boolean(prior && validRound(sourceRound) &&
    (!atReviewHead(prior.head) || prior.finding_id === id) &&
    currentSeverityRank && dispositionSeverityRank && currentSeverityRank <= dispositionSeverityRank &&
    (prior.verdict === 'disproved' || validDeferred(prior)));

  const row = {
    branch: e.REVIEW_BRANCH,
    head: e.REVIEW_HEAD,
    model,
    id,
    severity,
    file,
    line: lineNumber,
    verdict: '',
    artifact,
    perspective,
    text,
  };
  if (validRound(e.CR_REVIEW_ROUND)) row.round = Number(e.CR_REVIEW_ROUND);

  if (suppress) {
    row.verdict = prior.verdict;
    row.disposition_round = Number(sourceRound);
    row.disposition_severity = dispositionSeverity;
    if (prior.reason) row.reason = prior.reason;
    if (prior.deferred_to) row.deferred_to = prior.deferred_to;
    if (prior.fu_class && (prior.fu_class !== 'hardening' || prior.fu_why)) row.fu_class = prior.fu_class;
    if (prior.fu_why) row.fu_why = prior.fu_why;
    const ticket = prior.verdict === 'deferred' && prior.deferred_to ? ` [${prior.deferred_to}]` : '';
    const rounds = validRound(firstSeenRound) && String(firstSeenRound) !== String(sourceRound)
      ? `first seen r${firstSeenRound} · dispositioned r${sourceRound}`
      : `r${sourceRound}`;
    reraises.push(`${text} — RE-RAISE (${rounds} ${prior.verdict})${ticket}`);
  } else {
    // A point read again under its own number keeps its stored answer, so no
    // later step takes it for unanswered and writes another one over it.
    const held = occupied.get(id);
    const stored = held && states.get(findingKey(held.head, id, artifact, perspective));
    if (stored && stored.verdict) {
      for (const field of ['verdict', 'reason', 'reason_code', 'deferred_to', 'fu_class', 'fu_why']) {
        if (stored[field]) row[field] = stored[field];
      }
    }
    if (active[severity]) active[severity].push(text);
  }
  enriched.push(JSON.stringify(row));
}

for (const severity of Object.keys(active)) {
  fs.writeFileSync(path.join(e.PANEL_SPOOL_DIR, `.active-${severity}`), active[severity].join('\n'));
}
fs.writeFileSync(path.join(e.PANEL_SPOOL_DIR, '.reraises'), reraises.join('\n'));
process.stdout.write(enriched.length ? `${enriched.join('\n')}\n` : '');
