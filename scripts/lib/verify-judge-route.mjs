import { execFileSync } from 'node:child_process';
import { createHash, createHmac, timingSafeEqual } from 'node:crypto';
import { existsSync, readdirSync, readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { homedir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { aliasOfModel, classOfModel, decide, ledgerPath, loadTable } from '../lanes/route.mjs';
import { effectiveJudgeClass, LanePolicyError, loadLanesRegistry } from './judge-calibration.mjs';

const require = createRequire(import.meta.url);
const modelFamily = require('./model-family.cjs');

const sessionId = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/;
const t3SessionId = /^t3:([A-Za-z0-9](?:[A-Za-z0-9._:-]|%[0-9A-Fa-f]{2})*)$/;
const t3IdRefused = /\.\.|%2[ef]|%5c|%00/i;
function matchT3Session(session) {
  const m = typeof session === 'string' ? session.match(t3SessionId) : null;
  return m && m[1].length <= 256 && !t3IdRefused.test(m[1]) ? m : null;
}
const T3_LANES = new Set([
  't3', 'antigravity-t3', 'codex-t3', 'claude-t3', 'cursor-t3', 'grok-t3', 'copilot-t3',
]);
const SHA40 = /^[0-9a-f]{40}$/;
const API_LANES = { anthropic: 'api-claude', openai: 'api-openai', gemini: 'api-gemini' };
const API_RECORD_KEYS = ['lane', 'role', 'session_id', 'route_id', 'model', 'asked_effort', 'provider',
  'head', 'branch', 'pr', 'qid', 'verdict', 'verdict_sha256', 'artifact_sha256'];
const API_RECORD_V2_KEYS = [...API_RECORD_KEYS.slice(0, 7), 'repo', 'scope', 'pr', 'head', 'branch', 'base',
  'qid', 'verdict', 'verdict_sha256', 'artifact_sha256', 'question_sha256', 'lane_verdict', 'lane_sha256'];
const QID = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;
const BOUND_FROM = /^([A-Za-z0-9][A-Za-z0-9._-]*)\/([A-Za-z0-9][A-Za-z0-9._-]*)\.md$/;
const READ_SIGNED = String.raw`
. "$1/scripts/lib/handover-path.sh" && . "$1/scripts/lib/go-gate.sh" || exit 3
root=$(go_resolve_root "$1") && scope=$(go_verdict_scope "$1" "") || exit 3
dir="$root/$scope/verdicts/$2" file="$root/$scope/verdicts/$2/$3.md"
if [ -L "$dir" ] || [ -L "$file" ] || { [ -e "$file" ] && [ ! -f "$file" ]; }; then exit 6; fi
go_verdict_snapshot "$file" || exit 4
go_verdict_mac_ok_text "$GO_VERDICT_SNAP" "$scope" "$2" "$3" || exit 5
printf '%s' "$GO_VERDICT_SNAP"
`;
const PLAIN_BRANCH_GO = /^branch: .+\n(origin: .+\n)?(base: .+\n)?(prior: .+\nflipped: .+\n)?model: .+\neffort: .+\nprovider: .+\nroute_id: .+(\ntests-by-github: yes(\nsuite-skip: \S+)*)?$/;
const NARROWED = /^[ \t]*(delta-scope|delta-from|delta-judged|bound-from|reviewed-head)[ \t]*:/im;
const BARE_T3_JUDGES = ['claudeAgent', 'codex'];
const WHOLE_REVIEW = new Set(['trust', 'non-trust']);
const DEEP_EFFORTS =new Set(['high', 'xhigh']);
const STANDARD_EFFORTS = new Set(['medium', 'high', 'xhigh']);

const home = process.env.HOME || homedir();
const launchLogs = join(process.env.HIMMELCTL_CACHE_DIR || join(home, '.claude', 'himmel'), 'launch-logs');
const projects = join(home, '.claude', 'projects');

class RouteRefusal extends Error {}

function lines(path) {
  return readFileSync(path, 'utf8').split('\n').filter(line => line.trim());
}

function parseCli(argv) {
  const [route, head, writer, ...rest] = argv;
  const opts = {};
  const allowed = new Set(['--branch', '--model', '--provider', '--effort', '--pr', '--repo', '--bound-from', '--lane', '--lane-source', '--require-cross-family', '--delta-verified', '--branch-disposition', '--base', '--trust-change']);
  for (let i = 0; i < rest.length; i += 2) {
    const flag = rest[i];
    const value = rest[i + 1];
    if (!allowed.has(flag) || !value || Object.hasOwn(opts, flag.slice(2))) {
      throw new RouteRefusal('malformed verifier option');
    }
    opts[flag.slice(2)] = value;
  }
  if ((opts.lane || opts['lane-source']) && (opts.lane !== 'true' || !opts['lane-source'])) {
    throw new RouteRefusal('invalid verifier lane options');
  }
  if (opts.pr && !/^[1-9][0-9]*$/.test(opts.pr)) throw new RouteRefusal('invalid verifier PR number');
  if (Boolean(opts['branch-disposition']) !== Boolean(opts.base) ||
      (opts['branch-disposition'] && (opts['branch-disposition'] !== 'true' || opts.pr))) {
    throw new RouteRefusal('invalid branch-disposition option');
  }
  if (opts['require-cross-family'] && opts['require-cross-family'] !== 'true') {
    throw new RouteRefusal('invalid cross-family verifier option');
  }
  if (opts['delta-verified'] && !SHA40.test(opts['delta-verified'])) {
    throw new RouteRefusal('invalid delta-verified anchor head');
  }
  if (opts['trust-change'] && opts['trust-change'] !== 'true') {
    throw new RouteRefusal('invalid trust-change verifier option');
  }
  return { route, head, writer, opts };
}

function needsHigh(required, deep, asks, opts) {
  if (opts['trust-change'] === 'true') return true;
  if (asks.every(row => row.asked.phase === 'first' && row.asked.delta_class === 'non-trust')) return false;
  return required >= deep;
}

function isFindingAsk(row) {
  return row.asked?.kind === 'judge' && row.asked.phase === 're-judge' && row.asked.delta_class === 'finding';
}

function readsWholeBranch(row) {
  return row.asked.phase === 'first' && WHOLE_REVIEW.has(row.asked.delta_class);
}

function deltaAnchor(asks, head) {
  if (!asks.every(isFindingAsk)) throw new RouteRefusal('not a re-judge finding route');
  const judged = new Set(asks.map(row => row.asked.judged_head ?? null));
  if (judged.size > 1) throw new RouteRefusal('asks disagree on judged_head');
  const [j] = judged;
  if (j === null) throw new RouteRefusal('ask lacks judged_head');
  if (typeof j !== 'string' || !SHA40.test(j) || j === head) {
    throw new RouteRefusal('ask judged_head is not a distinct 40-hex head');
  }
  const priors = new Set(asks.map(row => row.asked.prior_qid ?? null));
  if (priors.has(null)) throw new RouteRefusal('ask lacks prior_qid');
  if (priors.size > 1) throw new RouteRefusal('asks disagree on prior_qid');
  const [q] = priors;
  if (typeof q !== 'string' || !QID.test(q)) throw new RouteRefusal('ask prior_qid is malformed');
  return { judged: j, qid: q };
}

function deltaAsk(argv) {
  if (argv.length !== 3 || !SHA40.test(argv[2])) throw new RouteRefusal('usage: --delta-ask <route> <head>');
  const [, route, head] = argv;
  const { judged, qid } = deltaAnchor(routeAsks(route, head), head);
  process.stdout.write(`${judged} ${qid}\n`);
}

function routeAsks(route, head) {
  const asks = lines(ledgerPath()).map(line => JSON.parse(line))
    .filter(row => row?.event === 'ask' && row.route_id === route);
  if (!asks.length || asks.some(row => row.asked?.kind !== 'judge' || row.asked.head !== head)) {
    throw new RouteRefusal('no unambiguous judge route for this head');
  }
  return asks;
}

function fieldValue(fields, prefix) {
  const matched = fields.filter(field => field.startsWith(prefix));
  if (matched.length > 1) throw new RouteRefusal(`ambiguous ${prefix} field in launch record`);
  return matched.length === 1 ? matched[0].slice(prefix.length) : null;
}

function nativeJudgeSessions(route) {
  const sessions = new Set();
  for (const log of readdirSync(launchLogs).filter(name => name.endsWith('.log'))) {
    for (const line of lines(join(launchLogs, log))) {
      const fields = line.split(/\s+/);
      if (!fields.includes(`route_id=${route}`)) continue;
      const sid = fields.filter(field => field.startsWith('session_id='));
      if (sid.length !== 1 || !sessionId.test(sid[0].slice(11)) ||
          !fields.includes('lane=native') || !fields.includes('role=judge')) {
        throw new RouteRefusal('a matched launch is not a readable native judge run');
      }
      sessions.add(sid[0].slice(11));
    }
  }
  return sessions;
}

function readGo(text) {
  const all = text.replaceAll('\r', '').split('\n');
  const at = all.findIndex(l => /^## Verdict\s*$/.test(l));
  const first = all.findIndex((l, i) => i > at && l.trim());
  if (at < 0 || first < 0) throw new RouteRefusal('the source record has no verdict line');
  const end = all.findIndex((l, i) => i > first + 1 && !l.trim());
  const header = all.slice(first + 2, end < 0 ? undefined : end);
  const field = (name, from = header) => from.filter(l => l.startsWith(`${name}: `)).map(l => l.slice(name.length + 2));
  return { text, line: all[first], header: header.join('\n'),
    'writer-session': field('writer-session', all.slice(0, at))[0],
    ...Object.fromEntries(['branch', 'origin', 'model', 'effort', 'provider', 'route_id'].map(k => [k, field(k)[0]])) };
}

function signedBranchGo(from, head, repo) {
  const m = from.match(BOUND_FROM);
  if (!m) throw new RouteRefusal('bound-from does not name a verdict record');
  let out;
  try {
    out = execFileSync('bash', ['-c', READ_SIGNED, 'read-signed', fileURLToPath(new URL('../..', import.meta.url)).replace(/\/$/, ''),
      m[1], m[2]], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'], timeout: 20000 });
  } catch (error) {
    const why = { 4: 'is missing or unreadable in the verdict folder of this repository', 5: 'carries no valid mac', 6: 'is a link or no regular file' }[error.status] ?? 'cannot be checked';
    throw new RouteRefusal(`the branch GO ${from} ${why}`);
  }
  const go = readGo(out);
  if (go.line !== `**GO** for head \`${head}\`.`) {
    throw new RouteRefusal(`${from} is no GO for head ${head}`);
  }
  if (!PLAIN_BRANCH_GO.test(go.header) || NARROWED.test(out.replaceAll('\r', ''))) {
    throw new RouteRefusal(`${from} is no plain branch GO`);
  }
  if (!go.origin) throw new RouteRefusal(`the branch GO ${from} names no origin, so its judge must sign it again`);
  if (go.origin !== repo?.toLowerCase()) throw new RouteRefusal(`the branch GO ${from} is no proof for another repository`);
  return go;
}

function t3JudgeLaunches(route, head, branchOpt, prOpt, boundFrom) {
  const launches = new Map();
  for (const log of readdirSync(launchLogs).filter(name => name.endsWith('.log'))) {
    for (const line of lines(join(launchLogs, log))) {
      const fields = line.split(/\s+/);
      if (!fields.includes(`route_id=${route}`)) continue;
      const sid = fieldValue(fields, 'session_id=');
      const lane = fieldValue(fields, 'lane=');
      const role = fieldValue(fields, 'role=');
      const model = fieldValue(fields, 'model=');
      const effort = fieldValue(fields, 'asked_effort=');
      const provider = fieldValue(fields, 'provider=');
      const launchHead = fieldValue(fields, 'head=');
      const launchBranch = fieldValue(fields, 'branch=');
      const launchPr = fieldValue(fields, 'pr=');
      const m = matchT3Session(sid);
      if (!m || !lane || !T3_LANES.has(lane) || role !== 'judge' ||
          !model || model === 'default' || !effort || !provider || !launchHead || !launchBranch) {
        throw new RouteRefusal('a matched launch is missing mandatory T3 judge dispatch fields');
      }
      if (launchHead !== head) {
        throw new RouteRefusal(`launch binding head ${launchHead} does not match verdict head ${head}`);
      }
      if (branchOpt && launchBranch !== branchOpt) {
        throw new RouteRefusal(`launch binding branch ${launchBranch} does not match verdict branch ${branchOpt}`);
      }
      if (launchPr === null && prOpt && !boundFrom) {
        throw new RouteRefusal('launch binding PR is missing, which only the bind of a signed trust GO allows');
      }
      if (launchPr !== null && (!/^[1-9][0-9]*$/.test(launchPr) || (prOpt && launchPr !== prOpt))) {
        throw new RouteRefusal('launch binding PR does not match verdict PR');
      }
      const existing = launches.get(sid);
      if (existing && (existing.lane !== lane || existing.model !== model || existing.effort !== effort ||
          existing.provider !== provider || existing.branch !== launchBranch || existing.pr !== launchPr)) {
        throw new RouteRefusal(`conflicting T3 launch bindings for ${sid}`);
      }
      launches.set(sid, {
        session: sid,
        threadId: m[1],
        lane,
        model,
        effort,
        provider,
        head: launchHead,
        branch: launchBranch,
        pr: launchPr,
      });
    }
  }
  return launches;
}

function showT3Thread(threadId) {
  const t3Bin = process.env.T3_SEND_BIN || join(home, '.t3', 'bin', 't3');
  let out;
  try {
    out = execFileSync(t3Bin, ['thread', 'show', threadId, '--messages', '0', '--json'], {
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'pipe'],
      timeout: 15000,
    });
  } catch {
    throw new RouteRefusal(`T3 thread record unreadable for ${threadId}`);
  }
  let parsed;
  try {
    parsed = JSON.parse(out);
  } catch {
    throw new RouteRefusal(`T3 thread record is not valid JSON for ${threadId}`);
  }
  const thread = parsed?.thread ?? parsed;
  if (!thread || thread.threadId !== threadId ||
      typeof thread.providerInstanceId !== 'string' || !thread.providerInstanceId ||
      typeof thread.model !== 'string' || !thread.model) {
    throw new RouteRefusal(`T3 thread record for ${threadId} is incomplete or mismatched`);
  }
  return thread;
}

function extractOptionEffort(opts) {
  if (!opts) return null;
  if (Array.isArray(opts)) {
    for (const item of opts) {
      if (item && (item.id === 'reasoningEffort' || item.id === 'thought_level' || item.id === 'effort') &&
          typeof item.value === 'string' && item.value) {
        return item.value;
      }
    }
    return null;
  }
  if (typeof opts === 'object') {
    for (const key of ['reasoningEffort', 'thought_level', 'effort']) {
      if (typeof opts[key] === 'string' && opts[key]) return opts[key];
    }
  }
  return null;
}

function extractThreadEffort(thread) {
  return extractOptionEffort(thread.latestRun?.options)
    || extractOptionEffort(thread.options)
    || (typeof thread.reasoningEffort === 'string' && thread.reasoningEffort ? thread.reasoningEffort : null)
    || (typeof thread.thoughtLevel === 'string' && thread.thoughtLevel ? thread.thoughtLevel : null)
    || (typeof thread.effort === 'string' && thread.effort ? thread.effort : null);
}

function readStrictJsonl(file) {
  if (!file || !existsSync(file)) {
    throw new RouteRefusal('author provenance ledger is missing');
  }
  let raw;
  try {
    raw = readFileSync(file, 'utf8');
  } catch {
    throw new RouteRefusal('author provenance ledger is unreadable');
  }
  const rows = [];
  for (const line of raw.split('\n')) {
    if (!line.trim()) continue;
    try {
      rows.push(JSON.parse(line));
    } catch {
      throw new RouteRefusal('author provenance ledger contains malformed JSON');
    }
  }
  return rows;
}

function gitCommonDir() {
  try {
    return execFileSync('git', ['rev-parse', '--path-format=absolute', '--git-common-dir'], {
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'ignore'],
      timeout: 5000,
    }).trim();
  } catch {
    return null;
  }
}

function collectBranchAuthors(branch) {
  if (!branch) {
    throw new RouteRefusal('cannot verify author provenance: verdict and launch binding name no branch');
  }
  const common = gitCommonDir();
  const crLedger = process.env.CR_LEDGER || (common ? join(common, 'cr-critic-scores.jsonl') : null);
  const rows = readStrictJsonl(crLedger);
  const recordFile = common ? join(common, 'cr-impl-family', branch) : undefined;
  const info = modelFamily.authors(rows, branch, recordFile);
  if (info.unverified) {
    throw new RouteRefusal(`author provenance for branch ${branch} holds an unverified lineage row`);
  }
  if (info.unknown.length > 0) {
    throw new RouteRefusal(`author provenance for branch ${branch} has unmapped model family (${info.unknown.join(', ')})`);
  }
  if (!info.ready || info.families.length === 0) {
    throw new RouteRefusal(`author provenance for branch ${branch} is incomplete or unrecorded`);
  }
  const families = new Set(info.families);
  const sessions = new Set();
  const state = modelFamily.sourceState(rows, branch);
  for (const source of Object.keys(state)) {
    sessions.add(source);
    if (source.startsWith('t3:')) sessions.add(source.slice(3));
  }
  if (existsSync(launchLogs)) {
    for (const log of readdirSync(launchLogs).filter(name => name.endsWith('.log'))) {
      for (const line of lines(join(launchLogs, log))) {
        const fields = line.split(/\s+/);
        if (!fields.includes('role=worker') || !fields.includes(`branch=${branch}`)) continue;
        const sid = fieldValue(fields, 'session_id=');
        if (sid) {
          sessions.add(sid);
          if (sid.startsWith('t3:')) sessions.add(sid.slice(3));
        }
        const model = fieldValue(fields, 'model=');
        if (model && model !== 'default') {
          const fam = modelFamily.familyOf(model);
          if (!fam) throw new RouteRefusal(`worker launch record for ${branch} has unmapped model ${model}`);
          families.add(fam);
        }
      }
    }
  }
  return { families, sessions };
}

function effectiveModels(session, projectDirs) {
  const file = `${session}.jsonl`;
  const found = projectDirs.filter(dir => dir.files.has(file));
  if (found.length !== 1) throw new RouteRefusal('a judge transcript is missing or ambiguous');
  const models = lines(join(found[0].path, file)).map(line => JSON.parse(line))
    .filter(row => row?.type === 'assistant' && row.message?.model !== '<synthetic>')
    .map(row => row.message?.model);
  if (!models.length || models.some(model => typeof model !== 'string')) {
    throw new RouteRefusal('a judge transcript has no readable effective model');
  }
  return new Set(models);
}

function verifyNative(table, registry, rank, required, deep, asks, route, writer, opts = {}) {
  if (!(opts['trust-change'] === 'true' ? DEEP_EFFORTS : STANDARD_EFFORTS).has(opts.effort)) {
    throw new RouteRefusal(`review effort ${opts.effort || 'absent'} is below the effort ${table.classes[required]} judge routes require`);
  }
  if (opts.provider && opts.provider.toLowerCase() !== 'claude') {
    throw new RouteRefusal(`native judge route refuses non-Claude provider ${opts.provider}`);
  }
  if (opts.model && opts.model.toLowerCase() !== 'unknown' && modelFamily.familyOf(opts.model) !== 'anthropic') {
    throw new RouteRefusal(`native judge route refuses non-Claude model ${opts.model}`);
  }
  const sessions = nativeJudgeSessions(route);
  if (!sessions.has(writer) || asks.some(row => row.tool_use_id || (row.session && !sessions.has(row.session)))) {
    throw new RouteRefusal('the route has an unresolved judge run or does not bind to the verdict session');
  }
  const projectDirs = readdirSync(projects, { withFileTypes: true }).filter(entry => entry.isDirectory())
    .map(entry => join(projects, entry.name)).map(path => ({ path, files: new Set(readdirSync(path)) }));
  for (const session of sessions) {
    for (const model of effectiveModels(session, projectDirs)) {
      if (modelFamily.familyOf(model) !== 'anthropic') {
        throw new RouteRefusal(`native judge transcript effective model ${model} is not an Anthropic model and does not belong to the native judge lane`);
      }
      if (!aliasOfModel(table, model)) throw new RouteRefusal('the effective model does not belong to the native judge lane');
      const effective = rank(classOfModel(table, model, registry));
      if (effective < 0) throw new RouteRefusal('a judge transcript has an unrecognized effective model');
      if (effective < required) {
        throw new RouteRefusal(`effective model ${model} is below the required ${table.classes[required]} route class`);
      }
    }
  }
}

function checkJudgeFamily(registry, opts, authorInfo, family, asks, model, artifact) {
  const same = authorInfo.families.has(family);
  if (same && opts['require-cross-family'] === 'true') {
    throw new RouteRefusal('strict cross-family verification requires a different judge family');
  }
  if (same && registry.judge_fallback?.allow_same_family_fallback !== true) {
    throw new RouteRefusal(`judge family ${family} matches author family`);
  }
  if (asks.some(row => (row.same_family_fallback ?? false) !== same || (same && row.model !== model)) ||
      (artifact && (artifact.same_family_fallback ?? false) !== same)) {
    throw new RouteRefusal('same_family_fallback provenance does not match the judge family and model');
  }
  return same;
}

function verifyT3(table, registry, rank, required, deep, asks, route, head, writer, threadId, opts) {
  const launches = t3JudgeLaunches(route, head, opts.branch, opts.pr, opts['bound-from']);
  if (launches.size === 0) {
    throw new RouteRefusal('the route has no authoritative T3 launch binding for this judge thread');
  }
  if (launches.size > 1) {
    throw new RouteRefusal('the route must bind to exactly one T3 judge launch record');
  }
  const writerLaunch = launches.get(writer);
  if (!writerLaunch) {
    throw new RouteRefusal('the route has no authoritative T3 launch binding for this judge thread');
  }
  const configured = (table.claude_instances?.judge ?? []).includes(writerLaunch.provider);
  if (opts['bound-from'] && !configured &&
      !(writerLaunch.pr !== null && BARE_T3_JUDGES.includes(writerLaunch.provider))) {
    throw new RouteRefusal(`${writerLaunch.provider} is no configured judge instance for this bind`);
  }
  if (opts.pr && (writerLaunch.pr === null || (opts['bound-from'] && configured))) {
    if (writerLaunch.pr === null && !asks.every(readsWholeBranch)) {
      throw new RouteRefusal('a launch that names no PR counts only for a judge asked with --phase first and --delta-class trust or non-trust');
    }
    const source = signedBranchGo(opts['bound-from'], head, opts.repo);
    if (opts.signed && opts.signed !== source.text) {
      throw new RouteRefusal(`the branch GO ${opts['bound-from']} is not the one in the verdict folder of this repository`);
    }
    const want = { 'writer-session': writer, branch: writerLaunch.branch, model: writerLaunch.model,
      effort: writerLaunch.effort, provider: writerLaunch.provider, route_id: route };
    for (const [key, value] of Object.entries(want)) {
      if (source[key] !== value) throw new RouteRefusal(`the branch GO ${opts['bound-from']} ${key} does not match the launch binding`);
    }
  }
  for (const row of asks) {
    if (row.tool_use_id) {
      throw new RouteRefusal('the route has an unresolved judge run');
    }
    const pinned = row.t3_thread || row.session;
    if (pinned && pinned !== writer && `t3:${pinned}` !== writer) {
      throw new RouteRefusal('the route ask does not bind to the matched T3 judge thread');
    }
  }
  const branch = opts.branch || writerLaunch.branch;
  const authorInfo = collectBranchAuthors(branch);
  const thread = showT3Thread(writerLaunch.threadId);
  if (thread.model !== writerLaunch.model) {
    throw new RouteRefusal(`T3 thread model ${thread.model} does not match launch binding ${writerLaunch.model}`);
  }
  if (thread.providerInstanceId !== writerLaunch.provider) {
    throw new RouteRefusal(`T3 thread provider ${thread.providerInstanceId} does not match launch binding ${writerLaunch.provider}`);
  }
  if (opts.model && opts.model !== thread.model) {
    throw new RouteRefusal(`verdict model ${opts.model} does not match T3 thread model ${thread.model}`);
  }
  if (opts.provider && opts.provider !== thread.providerInstanceId) {
    throw new RouteRefusal(`verdict provider ${opts.provider} does not match T3 thread provider ${thread.providerInstanceId}`);
  }
  const threadEffort = extractThreadEffort(thread);
  const effectiveEffort = threadEffort || writerLaunch.effort;
  if (threadEffort && threadEffort !== writerLaunch.effort) {
    throw new RouteRefusal(`T3 thread runtime effort ${threadEffort} does not match launch binding effort ${writerLaunch.effort}`);
  }
  if (opts.effort && opts.effort !== effectiveEffort) {
    throw new RouteRefusal(`verdict effort ${opts.effort} does not match review effort ${effectiveEffort}`);
  }
  if (authorInfo.sessions.has(writerLaunch.threadId) || authorInfo.sessions.has(writerLaunch.session)) {
    throw new RouteRefusal(`judge thread ${writerLaunch.threadId} is the author thread`);
  }
  const judgeFamily = modelFamily.familyOf(thread.model);
  if (!judgeFamily) {
    throw new RouteRefusal(`T3 judge model ${thread.model} has no recognized model family`);
  }
  checkJudgeFamily(registry, opts, authorInfo, judgeFamily, asks, thread.model);
  const effClass = effectiveJudgeClass(thread.providerInstanceId, thread.model, effectiveEffort, registry);
  const effective = rank(effClass);
  if (effective < 0) {
    throw new RouteRefusal(`T3 judge ${thread.providerInstanceId}/${thread.model} (${effectiveEffort}) is unranked or unratified`);
  }
  if (effective < required) {
    throw new RouteRefusal(`effective model ${thread.model} (${effClass}) is below the required ${table.classes[required]} route class`);
  }
  const high = needsHigh(required, deep, asks, opts);
  if (high && !DEEP_EFFORTS.has(effectiveEffort)) {
    throw new RouteRefusal(`review effort ${effectiveEffort} is below the required high effort for ${table.classes[required]} judge routes`);
  }
  if (!high && !STANDARD_EFFORTS.has(effectiveEffort)) {
    throw new RouteRefusal(`review effort ${effectiveEffort} is below the required medium effort for ${table.classes[required]} judge routes`);
  }
  if (/^antigravity/i.test(writerLaunch.lane) || /^(antigravity|gemini$)/i.test(thread.providerInstanceId)) {
    throw new RouteRefusal('Antigravity subscription judges are disabled. Use api-gemini');
  }
}

function routeLaunchLines(route) {
  if (!existsSync(launchLogs)) return [];
  return readdirSync(launchLogs).filter(name => name.endsWith('.log'))
    .flatMap(log => lines(join(launchLogs, log)))
    .filter(line => line.split(/\s+/).includes(`route_id=${route}`));
}

function isApiLaunch(line) {
  return line.split(/\s+/).some(field => field.startsWith('lane=api-'));
}

function sha256(file) {
  return createHash('sha256').update(readFileSync(file)).digest('hex');
}

function parseApiRecord(line) {
  const fields = line.split(' ');
  const v2 = fields.length === API_RECORD_V2_KEYS.length + 1;
  const keys = [...(v2 ? API_RECORD_V2_KEYS : API_RECORD_KEYS), 'mac'];
  if (fields.length !== keys.length || fields.some((field, i) => !field.startsWith(`${keys[i]}=`))) {
    throw new RouteRefusal('the API judge launch record is malformed');
  }
  const record = Object.fromEntries(fields.map((field, i) => [keys[i], field.slice(keys[i].length + 1)]));
  const key = readFileSync(join(home, '.config', 'himmel', 'go-hmac.key'), 'utf8').split('\n')[0];
  if (!/^[0-9a-f]{64}$/.test(key)) throw new RouteRefusal('no readable key to check the API judge launch record');
  const want = createHmac('sha256', Buffer.from(key, 'hex'))
    .update(`himmel-api-judge-v${v2 ? 2 : 1}|${fields.slice(0, -1).join(' ')}`).digest('hex');
  if (record.mac.length !== want.length || !timingSafeEqual(Buffer.from(record.mac), Buffer.from(want))) {
    throw new RouteRefusal('the API judge launch record signature does not verify');
  }
  return record;
}

function checkApiJudge(table, registry, rank, required, deep, asks, { provider, model, effort, branch, session }, opts = {}, artifact) {
  if (!Object.hasOwn(API_LANES, provider)) throw new RouteRefusal(`unknown API judge provider ${provider}`);
  const authorInfo = collectBranchAuthors(branch);
  if (authorInfo.sessions.has(session) || authorInfo.sessions.has(session.replace(/^t3:/, ''))) {
    throw new RouteRefusal('the API judge record was written by an author session');
  }
  const judgeFamily = modelFamily.familyOf(model);
  if (!judgeFamily) throw new RouteRefusal(`API judge model ${model} has no recognized model family`);
  const same = checkJudgeFamily(registry, opts, authorInfo, judgeFamily, asks, model, artifact);
  const effClass = effectiveJudgeClass(provider, model, effort, registry);
  const effective = rank(effClass);
  if (effective < 0) throw new RouteRefusal(`API judge ${provider}/${model} (${effort}) is unranked or unratified`);
  if (effective < required) {
    throw new RouteRefusal(`effective model ${model} (${effClass}) is below the required ${table.classes[required]} route class`);
  }
  if (!(needsHigh(required, deep, asks, opts) ? DEEP_EFFORTS : STANDARD_EFFORTS).has(effort)) {
    throw new RouteRefusal(`review effort ${effort} is below the effort ${table.classes[required]} judge routes require`);
  }
  return same;
}

function checkApiAsks(asks) {
  if (asks.some(row => row.tool_use_id)) throw new RouteRefusal('the route has an unresolved judge run');
}

function verifyApiScope(record, opts, verdict) {
  const prePrBranch = opts['branch-disposition'] === 'true' && !opts.pr && record.scope === 'branch';
  if (!(opts.pr || prePrBranch) || record.repo.toLowerCase() !== opts.repo?.toLowerCase()) {
    throw new RouteRefusal('API judge launch record repo or PR does not match the verdict');
  }
  const lane = opts.lane === 'true';
  if (record.scope === 'branch') {
    const source = `${record.qid}/${lane ? 'lane.md' : basename(verdict)}`;
    if (record.pr !== '-' || !record.base || record.base === '-' || opts['bound-from'] !== source) {
      throw new RouteRefusal('branch API judge requires bound-from naming its own source');
    }
    if (opts.base && record.base !== opts.base) throw new RouteRefusal('API judge base does not match the reviewed base');
  } else if (record.scope !== 'pr' || record.pr !== opts.pr || record.base !== '-' || opts['bound-from']) {
    throw new RouteRefusal('API judge launch record scope or pr does not match the verdict');
  }
  const question = join(launchLogs, `judge-question-${record.qid}.txt`);
  if (!existsSync(question) || sha256(question) !== record.question_sha256) {
    throw new RouteRefusal('the API judge question is missing or was changed');
  }
  if (lane) {
    const source = opts['lane-source'];
    if (record.provider !== 'anthropic' || record.lane_verdict !== 'GO' || !source ||
        !existsSync(source) || sha256(source) !== record.lane_sha256) {
      throw new RouteRefusal('the API judge lane GO is missing or was changed');
    }
  }
  if (opts.source && sha256(opts.source) !== (lane ? record.lane_sha256 : record.verdict_sha256)) {
    throw new RouteRefusal('the API judge source digest does not match');
  }
}

function bindCheck(argv) {
  const [, route, head, pr, repo, branch, base, source, flag] = argv;
  if (!(argv.length === 8 || (argv.length === 9 && flag === '--lane')) || !/^[1-9][0-9]*$/.test(pr) || !repo || !base) {
    throw new RouteRefusal('invalid bind arguments');
  }
  const launches = routeLaunchLines(route);
  if (!launches.some(isApiLaunch)) {
    const go = readGo(readFileSync(source, 'utf8'));
    const t3Match = matchT3Session(go['writer-session']);
    if (!t3Match) throw new RouteRefusal('the signed GO names no T3 judge session, and its route has no other launch record that binds');
    if (flag && !BARE_T3_JUDGES.includes(go.provider)) throw new RouteRefusal('a lane GO of this T3 judge cannot be bound');
    const { table, registry, rank, required, deep, asks } = routeRequirement(route, head);
    verifyT3(table, registry, rank, required, deep, asks, route, head, go['writer-session'], t3Match[1],
      { pr, repo, branch, model: go.model, provider: go.provider, effort: go.effort, signed: go.text,
        'bound-from': `${basename(dirname(source))}/${basename(source)}` });
    return;
  }
  if (launches.length !== 1) throw new RouteRefusal('the route must bind to exactly one API judge launch record');
  const record = parseApiRecord(launches[0]);
  if (record.scope !== 'branch') throw new RouteRefusal('binding requires a branch API judge record');
  const opts = { pr, repo, branch, base, source, 'bound-from': `${basename(dirname(source))}/${basename(source)}`,
    provider: record.provider, model: record.model, effort: record.asked_effort };
  if (flag) Object.assign(opts, { lane: 'true', 'lane-source': source });
  const { table, registry, rank, required, deep, asks } = routeRequirement(route, head);
  verifyApi(table, registry, rank, required, deep, asks, launches, route, head, record.session_id, opts, record);
}

function verifyApi(table, registry, rank, required, deep, asks, launches, route, head, writer, opts, parsed) {
  if (launches.length !== 1) throw new RouteRefusal('the route must bind to exactly one API judge launch record');
  const record = parsed ?? parseApiRecord(launches[0]);
  const v2 = Object.hasOwn(record, 'scope');
  if (!v2 && opts.lane) throw new RouteRefusal('lane verification requires API judge v2');
  if (record.role !== 'judge' || record.lane !== API_LANES[record.provider]) {
    throw new RouteRefusal('the API judge launch record names no API judge lane');
  }
  const expected = { route_id: route, head, session_id: writer, branch: opts.branch, model: opts.model,
    provider: opts.provider, asked_effort: opts.effort };
  if (!v2) expected.pr = opts.pr;
  for (const [key, value] of Object.entries(expected)) {
    if (record[key] !== value) throw new RouteRefusal(`API judge launch record ${key} does not match the verdict`);
  }
  if (!QID.test(record.qid)) throw new RouteRefusal('the API judge launch record qid is malformed');
  const artifactFile = join(launchLogs, `judge-call-${record.qid}.json`);
  if (!existsSync(artifactFile) || sha256(artifactFile) !== record.artifact_sha256) {
    throw new RouteRefusal('the API judge call artifact is missing or was changed');
  }
  const artifact = JSON.parse(readFileSync(artifactFile, 'utf8'));
  const claims = { status: 'RECORDED', qid: record.qid, pr: record.pr, head, verdict_head: head,
    model: record.model, verdict: record.verdict };
  if (v2 && opts.repo?.split('/').length === 3) {
    claims.origin = opts.repo.toLowerCase();
    opts = { ...opts, repo: opts.repo.slice(opts.repo.indexOf('/') + 1) };
  }
  if (v2) Object.assign(claims, { pr: record.pr === '-' ? null : record.pr,
    base: record.base === '-' ? null : record.base, branch: record.branch, question_sha256: record.question_sha256 });
  for (const [key, value] of Object.entries(claims)) {
    if (artifact[key] !== value) throw new RouteRefusal(`API judge call artifact ${key} does not match its launch record`);
  }
  const verdict = artifact.verdict_path;
  if (typeof verdict !== 'string' || basename(dirname(verdict)) !== record.qid ||
      !existsSync(verdict) || sha256(verdict) !== record.verdict_sha256) {
    throw new RouteRefusal('the verdict the API judge call recorded is missing or was changed');
  }
  if (v2) verifyApiScope(record, opts, verdict);
  if (record.verdict !== 'GO') throw new RouteRefusal('the API judge ruled NO-GO on this route, so it backs no GO');
  checkApiAsks(asks);
  checkApiJudge(table, registry, rank, required, deep, asks,
    { provider: record.provider, model: record.model, effort: record.asked_effort, branch: record.branch, session: writer }, opts, artifact);
}

function apiPreflight(argv) {
  const lane = argv.at(-1) === '--lane';
  if (lane) argv.pop();
  if (argv.length === 10 && (argv[9] === '-' || /^[1-9][0-9]*$/.test(argv[9]))) argv.pop();
  if (argv.length !== 9) throw new RouteRefusal('usage: --api-preflight <route> <head> <provider> <model> <effort> <branch> <qid> <session>');
  const [, route, head, provider, model, effort, branch, qid, session] = argv;
  if (lane && provider !== 'anthropic') throw new RouteRefusal('the lane rubric requires an anthropic judge');
  if (!sessionId.test(session) && !matchT3Session(session)) {
    throw new RouteRefusal('the writer session is no native or T3 judge session');
  }
  const { table, registry, rank, deep, asks, required } = routeRequirement(route, head);
  if (routeLaunchLines(route).some(line => !isApiLaunch(line) || !line.split(' ').includes(`qid=${qid}`))) {
    throw new RouteRefusal('the route already holds another launch record');
  }
  checkApiAsks(asks);
  if (checkApiJudge(table, registry, rank, required, deep, asks, { provider, model, effort, branch, session })) {
    process.stdout.write('same_family_fallback=true\n');
  }
}

function routeRequirement(route, head) {
  const table = loadTable();
  const registry = loadLanesRegistry();
  const rank = cls => table.classes.indexOf(cls);
  const trust = decide(table, {}, { kind: 'judge', phase: 'first', delta_class: 'trust', head }, registry);
  const asks = routeAsks(route, head);
  const ranks = [rank(trust.class), ...asks.map(row => rank(row.class))];
  const deep = rank('deep');
  if (deep < 0 || ranks.includes(-1) || ranks[0] < deep) throw new RouteRefusal('the required route class is unreadable');
  return { table, registry, rank, deep, asks, ranks, required: Math.max(...ranks) };
}

function verify(argv) {
  const { route, head, writer, opts } = parseCli(argv);
  const isNative = typeof writer === 'string' && sessionId.test(writer);
  const t3Match = matchT3Session(writer);
  if (!isNative && !t3Match) {
    throw new RouteRefusal('the verdict names no native or T3 judge session');
  }
  const requirement = routeRequirement(route, head);
  const { table, registry, rank, deep, asks, ranks } = requirement;
  let { required } = requirement;
  if (opts['delta-verified']) {
    if (!asks.every(isFindingAsk)) throw new RouteRefusal('not a re-judge finding route');
    if (asks.some(row => row.asked.judged_head !== opts['delta-verified'])) {
      throw new RouteRefusal('judged_head mismatch');
    }
    deltaAnchor(asks, head);
    required = Math.max(...ranks.slice(1));
  }
  const launches = routeLaunchLines(route);
  if (launches.some(isApiLaunch)) {
    verifyApi(table, registry, rank, required, deep, asks, launches, route, head, writer, opts);
  } else if (opts.lane) {
    throw new RouteRefusal('no API judge launch for the lane verdict');
  } else if (isNative) {
    if (opts['require-cross-family'] === 'true') throw new RouteRefusal('strict cross-family verification requires a T3 judge session');
    verifyNative(table, registry, rank, required, deep, asks, route, writer, opts);
  } else {
    verifyT3(table, registry, rank, required, deep, asks, route, head, writer, t3Match[1], opts);
  }
}

try {
  const argv = process.argv.slice(2);
  if (argv[0] === '--delta-ask') deltaAsk(argv);
  else if (argv[0] === '--bind-check') bindCheck(argv);
  else if (argv[0] === '--api-preflight') apiPreflight(argv);
  else verify(argv);
} catch (error) {
  const reason = error instanceof RouteRefusal || error instanceof LanePolicyError ? error.message : 'the route ledger, launch record or transcript could not be read';
  process.stdout.write(`judge route refused: ${reason}.\n`);
  process.exitCode = 2;
}
