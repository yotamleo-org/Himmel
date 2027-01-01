import { placeBacklog } from '../backlog.js';
import type { Command } from 'commander';
import { request, severityField } from '../client.js';
import { browseLine } from '../browse-line.js';
import { writeJiraBreadcrumb } from '../breadcrumb.js';
import { markdownToAdf } from '../adf.js';
import { fileArrival } from '../release/arrive.js';
import { mechanismOf } from '../release/version-writes.js';
import { appendAdmission } from './admissions-ledger.js';
import { readBodyFile } from './body-file.js';
import { assertIntakeGate, checkConsoleOverride, checkIntakeGate, chiefOverrideOf, INTAKE_GATES } from './intake-gate.js';
import { assertBacklogDecision, declaredFor, holdsRemainderAndResidual, nextResidualDepth, queueBacklogIntake, verifyWords } from './create.js';
import { agentSession, isBacklog, operatorDirectedRefusal } from '../release/filing-rules.js';
import { ancestorValue } from '../release/fence-ancestry.js';
import { parseLabels } from './labels.js';
import { requireSectorField, resolveSector, sectorField, sectorOf, sectorOptions } from './sector.js';
import { bodyDiagnostics, homeVerdict, type BodyInput, type Diagnostic } from '../plain-block.js';
import { assertVersionExists, buildFixVersionBody, projectFromKey, resolveAffectsVersion, versionReadBackError } from './versions.js';
import { PHASES, isPhaseLabel, phaseSwap, type Phase } from '../phase.js';
import { DEFAULT_PROOF_TARGET, PROOF_TARGETS, namesProofTarget, readProofMeta, upsertProofMeta, type ProofTarget } from '../proof-meta.js';
import { needsModelCallArg, proofTargetArg } from './proof-meta-args.js';

export interface EditOptions {
  priority?: string;
  severity?: string;
  title?: string;
  description?: string;
  appendSection?: string;
  parent?: string;
  labels?: string;
  addLabels?: string;
  removeLabels?: string;
  fixVersion?: string;
  addFixVersion?: string;
  affectsVersion?: string;
  sector?: string;
  phase?: string;
  needsModelCall?: boolean;
  proofTarget?: ProofTarget;
}

const writesBody = (o: EditOptions): boolean => o.description !== undefined || o.appendSection !== undefined;

const proofFlags = (o: EditOptions): boolean => o.needsModelCall !== undefined || o.proofTarget !== undefined;

export function phaseUsage(o: EditOptions): string | undefined {
  if (o.phase === undefined) return undefined;
  const names = `${PHASES.join(', ')} or none`;
  if (o.phase === 'waiting') return `Edit --phase: phase:waiting is retired: a wait is a ticket-hold.sh hold; --phase takes ${names}.`;
  if (o.phase !== 'none' && !(PHASES as readonly string[]).includes(o.phase)) return `Edit --phase takes ${names} (got '${o.phase}').`;
  if (o.labels !== undefined || o.removeLabels !== undefined) {
    return 'Edit --phase is mutually exclusive with --labels and --remove-labels: --phase swaps the phase label itself — pick one.';
  }
  if (o.addLabels !== undefined && parseLabels(o.addLabels).some(isPhaseLabel)) {
    return 'Edit --phase cannot be combined with an --add-labels phase: label: --phase swaps the phase label itself.';
  }
  return undefined;
}

export function buildEditFields(opts: EditOptions, sectors: readonly string[] = []): Record<string, unknown> {
  if ([opts.labels, opts.addLabels].some((arg) => arg !== undefined && parseLabels(arg).includes('backlog'))) {
    throw new Error('Backlog is a status. Use jira transition <key> Backlog --destination.');
  }
  if (opts.labels !== undefined && opts.addLabels !== undefined) {
    throw new Error(
      'Edit --labels and --add-labels are mutually exclusive: --labels replaces the full ' +
        'label set, --add-labels appends to it — pick one.',
    );
  }
  if (opts.removeLabels !== undefined && opts.labels !== undefined) {
    throw new Error(
      'Edit --remove-labels is mutually exclusive with --labels: --labels replaces the full label set, ' +
        '--remove-labels drops the named labels only (it combines with --add-labels in one update) — pick one.',
    );
  }
  if (opts.removeLabels !== undefined && opts.addLabels !== undefined) {
    const added = new Set(parseLabels(opts.addLabels));
    const both = parseLabels(opts.removeLabels).filter((l) => added.has(l));
    if (both.length > 0) {
      throw new Error(`Edit names ${both.join(', ')} in both --remove-labels and --add-labels; name each label in one of them.`);
    }
  }
  if (opts.fixVersion !== undefined && opts.addFixVersion !== undefined) {
    throw new Error(
      'Edit --fix-version and --add-fix-version are mutually exclusive: --fix-version replaces ' +
        'the full fixVersion set, --add-fix-version appends to it — pick one.',
    );
  }
  const fields: Record<string, unknown> = {};
  if (opts.priority) fields['priority'] = { name: opts.priority };
  if (opts.severity) {
    const field = severityField();
    if (!field) {
      throw new Error(
        'Edit --severity requires the JIRA_SEVERITY_FIELD env var to name the ' +
          'custom field ID (e.g. customfield_10016). Set it in .env and retry.', // env-literal-ok: example id in user-facing help text
      );
    }
    fields[field] = { value: opts.severity };
  }
  if (opts.title !== undefined) fields['summary'] = opts.title;
  if (opts.description !== undefined) fields['description'] = markdownToAdf(opts.description);
  if (opts.parent) fields['parent'] = { key: opts.parent };
  if (opts.labels !== undefined) fields['labels'] = parseLabels(opts.labels);
  if (opts.fixVersion !== undefined) fields['fixVersions'] = [{ name: opts.fixVersion }];
  if (opts.affectsVersion !== undefined) fields['versions'] = [{ name: opts.affectsVersion }];
  if (opts.sector !== undefined) fields[requireSectorField()] = { value: resolveSector(opts.sector, sectors) };
  if (
    Object.keys(fields).length === 0 &&
    opts.addLabels === undefined &&
    opts.removeLabels === undefined &&
    opts.addFixVersion === undefined &&
    opts.phase === undefined &&
    opts.appendSection === undefined &&
    !proofFlags(opts)
  ) {
    throw new Error(
      'Edit requires at least one of --priority, --severity, --title, --desc, --append-section, --parent, ' +
        '--labels, --add-labels, --remove-labels, --phase, --fix-version, --add-fix-version, --affects-version, --sector, --needs-model-call, or --proof-target',
    );
  }
  return fields;
}

export function buildAddLabelsUpdate(addLabels: string): { labels: Array<{ add: string }> } {
  return { labels: parseLabels(addLabels).map((label) => ({ add: label })) };
}

export function buildRemoveLabelsUpdate(removeLabels: string): { labels: Array<{ remove: string }> } {
  return { labels: parseLabels(removeLabels).map((label) => ({ remove: label })) };
}

function readBackFieldNames(o: EditOptions): string[] {
  const names: string[] = [];
  if (o.priority) names.push('priority');
  if (o.severity) {
    const sev = severityField();
    if (sev) names.push(sev);
  }
  if (o.title !== undefined) names.push('summary');
  if (writesBody(o) || proofFlags(o)) names.push('description');
  if (o.parent) names.push('parent');
  if (o.sector !== undefined) names.push(requireSectorField());
  if (o.labels !== undefined || o.addLabels !== undefined || o.removeLabels !== undefined || o.phase !== undefined) {
    names.push('labels');
  }
  if (o.fixVersion !== undefined || o.addFixVersion !== undefined) names.push('fixVersions');
  if (o.affectsVersion !== undefined) names.push('versions');
  return [...new Set(names)];
}

function adfText(node: unknown): string {
  const walk = (n: unknown): string => {
    if (!n || typeof n !== 'object') return '';
    const o = n as { text?: unknown; content?: unknown };
    const own = typeof o.text === 'string' ? o.text : '';
    const kids = Array.isArray(o.content) ? o.content.map(walk).join('') : '';
    return own + kids;
  };
  return walk(node).replace(/\s+/g, ' ').trim();
}

function formatMismatch(key: string, label: string, requested: string, actual: string | undefined): string {
  return (
    `Edit ${key}: ${label} was not changed — requested '${requested}' but the issue ` +
    `still reads '${actual || 'none'}' after the PUT.`
  );
}

function sameIgnoreCase(a: string | undefined, b: string): boolean {
  return a?.toLowerCase() === b.toLowerCase();
}

function verifyFieldReadBack(
  key: string,
  o: EditOptions,
  sent: Record<string, unknown>,
  got: Record<string, unknown>,
): string[] {
  const out: string[] = [];
  if (o.priority) {
    const actual = (got['priority'] as { name?: string } | null | undefined)?.name;
    if (!sameIgnoreCase(actual, o.priority)) out.push(formatMismatch(key, 'priority', o.priority, actual));
  }
  const sev = severityField();
  if (o.severity && sev) {
    const actual = (got[sev] as { value?: string } | null | undefined)?.value;
    if (!sameIgnoreCase(actual, o.severity)) out.push(formatMismatch(key, 'severity', o.severity, actual));
  }
  if (o.sector !== undefined) {
    const want = (sent[requireSectorField()] as { value: string }).value;
    const actual = sectorOf(got);
    if (actual !== want) out.push(formatMismatch(key, 'sector', want, actual));
  }
  if (o.title !== undefined) {
    const actual = got['summary'] as string | undefined;
    if (actual?.trim() !== o.title.trim()) out.push(formatMismatch(key, 'title', o.title, actual));
  }
  if (writesBody(o)) {
    const want = adfText(sent['description']);
    const actual = adfText(got['description']);
    if (actual !== want) out.push(formatMismatch(key, 'description', want, actual));
  }
  return out;
}

function verifyProofReadBack(key: string, o: EditOptions, got: Record<string, unknown>): string[] {
  if (!proofFlags(o)) return [];
  const out: string[] = [];
  const read = readProofMeta(got['description']);
  const invalid = (name: string): string => read.invalid.filter((l) => l.startsWith(name)).join('; ');
  if (o.needsModelCall !== undefined && (read.needs_model_call !== o.needsModelCall || invalid('needs_model_call'))) {
    out.push(formatMismatch(
      key,
      'needs_model_call',
      o.needsModelCall ? 'yes' : 'no',
      invalid('needs_model_call') || (read.needs_model_call === null ? undefined : read.needs_model_call ? 'yes' : 'no'),
    ));
  }
  const named = namesProofTarget(got['description']);
  if (o.proofTarget !== undefined && (read.proof_target !== o.proofTarget || invalid('proof_target') || !named)) {
    out.push(formatMismatch(key, 'proof_target', o.proofTarget, invalid('proof_target') || (named ? read.proof_target : undefined)));
  }
  return out;
}

function verifyLabelReadBack(key: string, o: EditOptions, got: Record<string, unknown>): string[] {
  const out: string[] = [];
  const labels = Array.isArray(got['labels']) ? (got['labels'] as string[]) : [];
  if (o.labels !== undefined) {
    const want = parseLabels(o.labels);
    if (new Set(want).size !== new Set(labels).size || !want.every((l) => labels.includes(l))) {
      out.push(formatMismatch(key, 'labels', want.join(', '), labels.join(', ')));
    }
  }
  if (o.addLabels !== undefined) {
    const want = parseLabels(o.addLabels);
    if (!want.every((l) => labels.includes(l))) out.push(formatMismatch(key, 'add-labels', want.join(', '), labels.join(', ')));
  }
  if (o.removeLabels !== undefined) {
    const want = parseLabels(o.removeLabels);
    if (!Array.isArray(got['labels'])) out.push(formatMismatch(key, 'remove-labels', `without ${want.join(', ')}`, 'labels not returned'));
    else if (want.some((l) => labels.includes(l))) out.push(formatMismatch(key, 'remove-labels', `without ${want.join(', ')}`, labels.join(', ')));
  }
  if (o.phase !== undefined) {
    const want = o.phase === 'none' ? [] : [`phase:${o.phase}`];
    const phases = labels.filter(isPhaseLabel);
    if (!Array.isArray(got['labels']) || phases.length !== want.length || !want.every((l) => phases.includes(l))) {
      out.push(formatMismatch(key, 'phase', want[0] ?? 'no phase label', Array.isArray(got['labels']) ? phases.join(', ') : 'labels not returned'));
    }
  }
  return out;
}

function verifyVersionReadBack(key: string, o: EditOptions, got: Record<string, unknown>): string[] {
  const out: string[] = [];
  const versions = Array.isArray(got['fixVersions'])
    ? (got['fixVersions'] as Array<{ name?: string }>).map((v) => v.name ?? '')
    : [];
  if (o.fixVersion !== undefined) {
    if (versions.length !== 1 || versions[0] !== o.fixVersion) {
      out.push(formatMismatch(key, 'fix-version', o.fixVersion, versions.join(', ')));
    }
  }
  if (o.addFixVersion !== undefined && !versions.includes(o.addFixVersion)) {
    out.push(formatMismatch(key, 'add-fix-version', o.addFixVersion, versions.join(', ')));
  }
  if (o.affectsVersion !== undefined) {
    const affects = Array.isArray(got['versions'])
      ? (got['versions'] as Array<{ name?: string }>).map((v) => v.name ?? '')
      : [];
    if (affects.length !== 1 || affects[0] !== o.affectsVersion) {
      out.push(formatMismatch(key, 'affects-version', o.affectsVersion, affects.join(', ')));
    }
  }
  return out;
}

function verifyReadBack(
  key: string,
  o: EditOptions,
  sent: Record<string, unknown>,
  got: Record<string, unknown>,
): string[] {
  const out = [...verifyFieldReadBack(key, o, sent, got), ...verifyProofReadBack(key, o, got)];
  if (o.parent) {
    const actual = (got['parent'] as { key?: string } | null | undefined)?.key;
    if (!sameIgnoreCase(actual, o.parent)) out.push(formatMismatch(key, 'parent', o.parent, actual));
  }
  out.push(...verifyLabelReadBack(key, o, got), ...verifyVersionReadBack(key, o, got));
  return out;
}

async function stampResidual(key: string, options: EditOptions & { residualOf?: string }): Promise<string[]> {
  const parent = options.residualOf as string;
  if (!/^[A-Z][A-Z0-9]*-[0-9]+$/.test(parent)) {
    throw new Error(`--residual-of must be a ticket key like PROJ-123 (got '${parent}')`);
  }
  if (parent === key) {
    throw new Error(`Edit ${key}: a ticket cannot be its own residual parent.`);
  }
  const clashing = (
    [
      ['--labels', options.labels],
      ['--add-labels', options.addLabels],
      ['--remove-labels', options.removeLabels],
      ['--fix-version', options.fixVersion],
      ['--add-fix-version', options.addFixVersion],
      ['--affects-version', options.affectsVersion],
    ] as const
  ).filter(([, v]) => v !== undefined);
  if (clashing.length > 0) {
    throw new Error(`Edit --residual-of cannot be combined with ${clashing.map(([f]) => f).join(', ')}: it sets the labels and versions itself.`);
  }
  const parentIssue = await request<{ fields?: { labels?: string[] } }>('GET', `/issue/${parent}?fields=labels`);
  const parentLabels = parentIssue.fields?.labels;
  if (!Array.isArray(parentLabels)) {
    throw new Error(`Edit ${key}: the read of ${parent} carried no labels list; refusing to guess the residual depth.`);
  }
  const depth = nextResidualDepth(parentLabels);
  options.addLabels = `residual-depth-${depth}`;
  options.affectsVersion = 'current';
  if (depth < 2) return [];
  const own = await request<{ fields?: { fixVersions?: Array<{ name?: string }> } }>('GET', `/issue/${key}?fields=fixVersions`);
  const ownVersions = own.fields?.fixVersions;
  if (!Array.isArray(ownVersions)) {
    throw new Error(`Edit ${key}: the read of ${key} carried no fixVersions list; refusing to skip the fix-version drop.`);
  }
  return ownVersions.map((v) => v.name ?? '').filter((name) => name !== '');
}

export function newViolations(before: Diagnostic[], after: Diagnostic[]): Diagnostic[] {
  const had = new Set(before.filter((d) => d.severity === 'error').map((d) => `${d.rule}\u0000${d.field}`));
  return after.filter((d) => d.severity === 'error' && !had.has(`${d.rule}\u0000${d.field}`));
}

interface Snapshot {
  type: string;
  description: unknown;
  labels: string[];
  parent?: string;
  sector?: string;
}

function labelsAfter(current: string[], o: EditOptions): string[] {
  if (o.labels !== undefined) return parseLabels(o.labels);
  let out = [...current];
  if (o.addLabels !== undefined) out = [...new Set([...out, ...parseLabels(o.addLabels)])];
  if (o.removeLabels !== undefined) {
    const drop = new Set(parseLabels(o.removeLabels));
    out = out.filter((l) => !drop.has(l));
  }
  if (o.phase !== undefined) out = [...out.filter((l) => !isPhaseLabel(l)), ...(o.phase === 'none' ? [] : [`phase:${o.phase}`])];
  return out;
}

function contractDiagnostics(t: Snapshot, body: BodyInput, sectors: readonly string[] | undefined): Diagnostic[] {
  const out = bodyDiagnostics(body, t.type, t.labels).filter((d) => d.rule !== 'proof.repro');
  const home = homeVerdict(t.type, { sector: t.sector, parent: t.parent, labels: t.labels }, sectors);
  if (home.action !== 'ok') out.push({ rule: 'home', field: 'home', severity: home.action === 'refuse' ? 'error' : 'warning', message: home.message });
  return out;
}

interface Appended {
  base: unknown;
  description: unknown;
}

async function checkEditContract(key: string, o: EditOptions, appended?: Appended): Promise<string[]> {
  const sectorId = sectorField();
  let got: { fields?: Record<string, unknown> };
  try {
    got = await request<{ fields?: Record<string, unknown> }>('GET', `/issue/${key}?fields=description,labels,parent,issuetype${sectorId ? `,${sectorId}` : ''}`);
  } catch (e) {
    throw new Error(`Edit ${key}: the current ticket could not be read (${(e as Error).message}); refusing to edit it blind.`);
  }
  const f = got.fields;
  const type = (f?.['issuetype'] as { name?: string } | undefined)?.name;
  if (!f || !type || !Array.isArray(f['labels'])) {
    throw new Error(`Edit ${key}: the read of the current ticket carried no issue type or labels; refusing to edit it blind.`);
  }
  const before: Snapshot = {
    type, description: f['description'] ?? null, labels: f['labels'] as string[],
    parent: (f['parent'] as { key?: string } | undefined)?.key, sector: sectorId ? sectorOf(f) : undefined,
  };
  if (appended !== undefined && JSON.stringify(before.description) !== JSON.stringify(appended.base)) {
    throw new Error(`Edit ${key}: the description changed while this edit ran; nothing was written. Run it again.`);
  }
  const sectors = sectorId ? await sectorOptions() : undefined;
  const after: Snapshot = {
    ...before, labels: labelsAfter(before.labels, o), parent: o.parent ?? before.parent,
    sector: o.sector !== undefined && sectors ? resolveSector(o.sector, sectors) : before.sector,
  };
  const was = contractDiagnostics(before, { format: 'adf', body: before.description }, sectors);
  const will = contractDiagnostics(after, o.description !== undefined ? { format: 'markdown', body: o.description } : { format: 'adf', body: appended?.description ?? before.description }, sectors);
  if (!holdsRemainderAndResidual(before.labels) && holdsRemainderAndResidual(after.labels)) {
    throw new Error(before.labels.includes('remainder')
      ? `${key} is a remainder of its parent, not a review residual; nothing changed`
      : `${key}: the labels would hold remainder and a review residual label, which never share a ticket; nothing changed`);
  }
  const broken = newViolations(was, will);
  if (broken.length > 0) {
    throw new Error(`Edit ${key}: refused, nothing was written: the edit would break the ticket standard: ${broken.map((d) => d.message).join('; ')}`);
  }
  const kept = will.filter((d) => d.severity === 'error');
  if (kept.length > 0) {
    console.error(`jira: warning: ${key} still lacks: ${kept.map((d) => d.message).join('; ')} (a gap the ticket already had; this edit adds none)`);
  }
  return before.labels;
}

const touchesContract = (o: EditOptions): boolean =>
  writesBody(o) || o.labels !== undefined || o.addLabels !== undefined || o.removeLabels !== undefined ||
  o.parent !== undefined || o.sector !== undefined || o.phase !== undefined;

function editDecision(key: string, o: { decision?: string; words?: string }): string | undefined {
  if (o.decision === undefined && o.words === undefined) return undefined;
  return verifyWords(o, declaredFor(projectFromKey(key)))?.decision;
}

async function checkParkedBug(key: string, o: EditOptions, dropsVersions: boolean, decision?: string): Promise<void> {
  if (o.fixVersion !== undefined || o.addFixVersion !== undefined) return;
  const high = (p: string | undefined): boolean => /^(high|highest|critical|blocker)$/i.test(p ?? '');
  const security = (l: string[]): boolean => l.some((x) => x.toLowerCase() === 'security');
  const adds = [o.labels, o.addLabels].some((arg) => arg !== undefined && security(parseLabels(arg)));
  if (!dropsVersions && !adds && !high(o.priority)) return;
  const got = await request<{ fields?: { issuetype?: { name?: string }; priority?: { name?: string } | null; labels?: string[]; status?: { name?: string } } }>(
    'GET', `/issue/${key}?fields=issuetype,priority,labels,status`);
  const f = got.fields;
  const type = f?.issuetype?.name;
  const status = f?.status?.name;
  if (!type || !status || !Array.isArray(f?.labels)) {
    throw new Error(`Edit ${key}: the read of the current ticket carried no issue type, status or labels; refusing to edit it blind.`);
  }
  if (type.toLowerCase() !== 'bug') return;
  const priority = o.priority ?? f.priority?.name;
  const labels = labelsAfter(f.labels, o);
  const parks = dropsVersions && (status.toLowerCase() === 'to do' || isBacklog(status, labels));
  const raises = isBacklog(status, labels) && ((high(priority) && !high(f.priority?.name)) || (security(labels) && !security(f.labels)));
  if (parks || raises) assertBacklogDecision({ type, priority, labels: labels.join(',') || undefined, decision });
}

function readBodies(options: EditOptions & { desc?: string; descFile?: string }): void {
  if (options.descFile !== undefined) {
    options.description = readBodyFile(options.descFile, '--desc-file');
  } else if (options.desc !== undefined && options.description === undefined) {
    options.description = options.desc;
  }
  if (options.appendSection === undefined) return;
  if (options.description !== undefined) {
    throw new Error('Edit --append-section is mutually exclusive with --desc, --description and --desc-file: it adds to the description, they replace it — pick one.');
  }
  options.appendSection = readBodyFile(options.appendSection, '--append-section');
}

async function appendToDescription(key: string, markdown: string, fields: Record<string, unknown>): Promise<Appended> {
  const added = markdownToAdf(markdown).content;
  if (added.length === 0) throw new Error(`Edit ${key}: the --append-section file is empty; nothing was changed.`);
  const got = await request<{ fields?: { description?: { content?: unknown[] } | null } }>('GET', `/issue/${key}?fields=description`);
  const current = got.fields?.description;
  if (current === undefined) {
    throw new Error(`Edit ${key}: the read of the current ticket carried no description field; refusing to append blind.`);
  }
  fields['description'] = { type: 'doc', version: 1, ...current, content: [...(current?.content ?? []), ...added] };
  return { base: current, description: fields['description'] };
}

async function setProofMeta(key: string, options: EditOptions, fields: Record<string, unknown>): Promise<void> {
  const base = fields['description'] ?? (await request<{ fields?: { description?: unknown } }>('GET', `/issue/${key}?fields=description`)).fields?.description;
  fields['description'] = upsertProofMeta(base, { needsModelCall: options.needsModelCall, proofTarget: options.proofTarget });
}

async function fetchEditReadBack(
  key: string,
  names: string[],
  fixVersion?: string,
): Promise<{ fields?: Record<string, unknown> }> {
  let got: { fields?: Record<string, unknown> };
  try {
    got = await request<{ fields?: Record<string, unknown> }>('GET', `/issue/${key}?fields=${names.join(',')}`);
  } catch (e) {
    if (fixVersion !== undefined) throw versionReadBackError(key, fixVersion, e);
    throw new Error(`Edit ${key}: the PUT was sent but the read-back failed (${(e as Error).message}); the outcome is unconfirmed.`);
  }
  if (fixVersion !== undefined && !Array.isArray(got?.fields?.['fixVersions'])) {
    throw versionReadBackError(key, fixVersion, new Error('read-back returned no fixVersions list'));
  }
  return got;
}

function checkEditSessionGuards(options: EditOptions): void {
  const bridge = process.env['HIMMEL_BRIDGE_SESSION'] === '1' && ancestorValue('HIMMEL_BRIDGE_SESSION') === '1';
  const agent = agentSession();
  const selfTag = operatorDirectedRefusal(options.labels, bridge, 'edit', agent) ?? operatorDirectedRefusal(options.addLabels, bridge, 'edit', agent);
  if (selfTag !== undefined) throw new Error(`jira edit: ${selfTag}`);
  const phaseRefusal = phaseUsage(options);
  if (phaseRefusal !== undefined) {
    console.error(phaseRefusal);
    process.exit(2);
  }
}

async function checkEditVersionGate(
  key: string,
  options: EditOptions & { gate?: string; chiefOverride?: string; decision?: string; words?: string },
) {
  const project = projectFromKey(key);
  if (options.fixVersion !== undefined) {
    await assertVersionExists(project, options.fixVersion);
  }
  if (options.addFixVersion !== undefined) {
    await assertVersionExists(project, options.addFixVersion);
  }
  const target = options.fixVersion ?? options.addFixVersion;
  const decision = editDecision(key, options);
  if (options.gate !== undefined) assertIntakeGate(options.gate);
  let overrideReason: string | undefined;
  const override = chiefOverrideOf(options);
  if (override !== undefined) {
    overrideReason = checkConsoleOverride(override);
    if (target === undefined) throw new Error('--chief-override needs the --fix-version or --add-fix-version to admit into');
  }
  const admission =
    target === undefined
      ? undefined
      : await checkIntakeGate(project, [{ name: target }], {
          gate: options.gate,
          override: overrideReason !== undefined,
        });
  return { target, decision, overrideReason, admission };
}

async function buildEditPutBody(
  key: string,
  options: EditOptions,
  fields: Record<string, unknown>,
  dropFixVersions: string[],
  appended: Appended | undefined,
): Promise<{ fields?: Record<string, unknown>; update?: Record<string, unknown> }> {
  const body: { fields?: Record<string, unknown>; update?: Record<string, unknown> } = {};
  if (Object.keys(fields).length > 0) body.fields = fields;
  const update: Record<string, unknown> = {};
  const labelOps = [
    ...(options.removeLabels !== undefined ? buildRemoveLabelsUpdate(options.removeLabels).labels : []),
    ...(options.addLabels !== undefined ? buildAddLabelsUpdate(options.addLabels).labels : []),
  ];
  if (labelOps.length > 0) update['labels'] = labelOps;
  if (options.addFixVersion !== undefined) {
    Object.assign(update, buildFixVersionBody('add', options.addFixVersion).update);
  }
  if (dropFixVersions.length > 0) {
    update['fixVersions'] = dropFixVersions.map((name) => ({ remove: { name } }));
  }
  const current = touchesContract(options) ? await checkEditContract(key, options, appended) : [];
  if (options.phase !== undefined) {
    const nextOps = [...((update['labels'] as unknown[] | undefined) ?? []), ...phaseSwap(current, options.phase as Phase | 'none').labels];
    if (nextOps.length > 0) update['labels'] = nextOps;
  }
  if (Object.keys(update).length > 0) body.update = update;
  return body;
}

function droppedVersionMismatches(key: string, dropFixVersions: string[], readBackVersions: unknown): string[] {
  if (dropFixVersions.length === 0) return [];
  if (!Array.isArray(readBackVersions)) {
    return [
      `Edit ${key}: fix-version was not changed — requested removal of '${dropFixVersions.join(', ')}' but the read-back carried no fixVersions list, so the removal is unproven.`,
    ];
  }
  const stillThere = dropFixVersions.filter((name) => (readBackVersions as Array<{ name?: string }>).some((v) => v.name === name));
  if (stillThere.length === 0) return [];
  return [
    `Edit ${key}: fix-version was not changed — requested removal of '${stillThere.join(', ')}' but the issue still carries it after the PUT.`,
  ];
}

async function recordEditLanding(
  key: string,
  target: string,
  gate: string | undefined,
  overrideReason: string | undefined,
  admission: Awaited<ReturnType<typeof checkIntakeGate>>,
): Promise<void> {
  try {
    if (overrideReason !== undefined) appendAdmission({ version: target, key, kind: 'override', reason: overrideReason });
    if (admission) appendAdmission({ ...admission, key });
  } catch (e) {
    console.error(`Edited ${key} but writing the admissions ledger row failed: ${(e as Error).message}`);
    process.exit(1);
  }
  for (const l of fileArrival(key, [target], {
    mechanism: mechanismOf(undefined),
    ...(gate !== undefined ? { gate } : {}),
    ...(overrideReason !== undefined ? { evidence: { chief_override: overrideReason } } : {}),
  })) console.error(l.startsWith('ARRIVAL-UNFILED') ? `WARN: ${l}` : l);
  await placeBacklog(key, 'To Do');
}

export function registerEdit(program: Command): void {
  program
    .command('edit <key>')
    .description(
      'Edit a Jira issue (priority, severity, title, description, parent, labels, and/or fix version)',
    )
    .option('--priority <p>', 'Priority: Highest|High|Medium|Low|Lowest')
    .option('--severity <s>', 'Severity (custom field): free text')
    .option('--sector <s>', 'Sector (single-select custom field; unknown option refused)')
    .option('--title <t>', 'New summary/title (plain text)')
    .option(
      '--desc <d>',
      'New description (markdown; converted to ADF). Alias of --description.',
    )
    .option('--description <d>', 'New description (markdown; converted to ADF)')
    .option(
      '--desc-file <path>',
      'Read the markdown description from a file (overrides --desc/--description; ' +
        'keeps the shell command single-line for multi-line descriptions)',
    )
    .option(
      '--append-section <path>',
      'Add the markdown in this file to the end of the description; what the ticket already holds is sent back ' +
        'as Jira returned it (mutually exclusive with --desc, --description and --desc-file)',
    )
    .option('--parent <key>', 'Parent issue key (e.g. epic) — re-parents the issue')
    .option(
      '--labels <labels>',
      'REPLACE the issue labels with this comma-separated set (full-replace: ' +
        'existing labels not listed are removed)',
    )
    .option(
      '--add-labels <labels>',
      'APPEND these comma-separated labels without touching existing ones ' +
        '(mutually exclusive with --labels)',
    )
    .option(
      '--remove-labels <labels>',
      'DROP these comma-separated labels without touching the others ' +
        '(mutually exclusive with --labels; with --add-labels both go in one update, removes first, and no label may be named in both)',
    )
    .option(
      '--phase <p>',
      `Swap the ticket's phase label for phase:<p> in one update (${PHASES.join('|')}|none; ` +
        'mutually exclusive with --labels, --remove-labels and an --add-labels phase: label)',
    )
    .option(
      '--fix-version <name>',
      'REPLACE the issue fixVersions with this single version (validated against the ' +
        "project's versions; full-replace)",
    )
    .option(
      '--add-fix-version <name>',
      'APPEND this version to fixVersions without touching existing ones ' +
        '(validated against the project\'s versions; mutually exclusive with --fix-version)',
    )
    .option(
      '--affects-version <name>',
      'REPLACE the issue affectsVersions with this single version (validated against the ' +
        "project's versions; `current` = the earliest unreleased version)",
    )
    .option(
      '--residual-of <key>',
      'Stamp this ticket as a review residual of <key>: adds residual-depth-<parent depth + 1>, ' +
        'sets affectsVersion to the current version, and at depth 2 or more drops its fixVersions ' +
        '(cannot be combined with the label or version flags)',
    )
    .option(
      '--gate <reason>',
      `Required to move a ticket into a frozen version (${INTAKE_GATES}); recorded in the admissions ledger`,
    )
    .option(
      '--chief-override <reason>',
      'Chief only: admit into a frozen version without a gate; the reason is recorded in the admissions ledger',
    )
    .option('--needs-model-call <yes|no>', 'Set the needs_model_call line in the description (yes or no)', needsModelCallArg)
    .option('--proof-target <target>', `Set the proof_target line in the description: ${PROOF_TARGETS.join('|')} (a body with no line reads as ${DEFAULT_PROOF_TARGET})`, proofTargetArg)
    .option('--decision <n>', 'The operator decision that lets this edit leave a High or security Bug in the backlog; needs --words')
    .option('--words <text>', 'The operator\'s exact words in that decision file')
    .option('--by <O-id>', 'The operator record a version change carries out; an edit that takes the ticket out of an open declared version needs it')
    .action(async (key: string, options: EditOptions & { desc?: string; descFile?: string; gate?: string; chiefOverride?: string; residualOf?: string; by?: string; decision?: string; words?: string }) => {
      checkEditSessionGuards(options);
      readBodies(options);
      const dropFixVersions = options.residualOf === undefined ? [] : await stampResidual(key, options);
      if (options.affectsVersion !== undefined) {
        options.affectsVersion = await resolveAffectsVersion(projectFromKey(key), options.affectsVersion);
      }
      const fields = buildEditFields(options, options.sector !== undefined ? await sectorOptions() : []);
      const appended = options.appendSection === undefined ? undefined : await appendToDescription(key, options.appendSection, fields);
      if (proofFlags(options)) await setProofMeta(key, options, fields);
      const { target, decision, overrideReason, admission } = await checkEditVersionGate(key, options);
      const body = await buildEditPutBody(key, options, fields, dropFixVersions, appended);
      if (body.fields !== undefined || body.update !== undefined) {
        await checkParkedBug(key, options, dropFixVersions.length > 0, decision);
        if (target !== undefined) await placeBacklog(key, 'To Do', false);
        if (options.by !== undefined) await request('PUT', `/issue/${key}`, body, undefined, { leave: { by: options.by } });
        else await request('PUT', `/issue/${key}`, body);
      }
      const names = [...new Set([...readBackFieldNames(options), ...(dropFixVersions.length > 0 ? ['fixVersions'] : [])])];
      if (names.length > 0) {
        const got = await fetchEditReadBack(key, names, options.fixVersion);
        const mismatches = [
          ...verifyReadBack(key, options, fields, got.fields ?? {}),
          ...droppedVersionMismatches(key, dropFixVersions, got.fields?.['fixVersions']),
        ];
        const landed = Array.isArray(got.fields?.['fixVersions']) &&
          (got.fields['fixVersions'] as Array<{ name?: string }>).some((v) => v.name === target);
        if (target !== undefined && landed) {
          await recordEditLanding(key, target, options.gate, overrideReason, admission);
        }
        if (mismatches.length > 0) throw new Error(mismatches.join('\n'));
      }
      if (dropFixVersions.length > 0) {
        queueBacklogIntake(key, 'a residual of depth 2 or more dropped its version to the backlog');
        await placeBacklog(key, 'Backlog');
      }
      writeJiraBreadcrumb(key);
      console.log(`${key} edited`);
      const browse = browseLine(key);
      if (browse) console.log(browse);
    });
}
