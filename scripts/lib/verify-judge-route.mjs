import { readdirSync, readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { aliasOfModel, classOfModel, decide, ledgerPath, loadTable } from '../lanes/route.mjs';

const sessionId = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/;
const home = process.env.HOME || homedir();
const launchLogs = join(process.env.HIMMELCTL_CACHE_DIR || join(home, '.claude', 'himmel'), 'launch-logs');
const projects = join(home, '.claude', 'projects');

class RouteRefusal extends Error {}

function lines(path) {
  return readFileSync(path, 'utf8').split('\n').filter(line => line.trim());
}

function routeAsks(route, head) {
  const asks = lines(ledgerPath()).map(line => JSON.parse(line))
    .filter(row => row?.event === 'ask' && row.route_id === route);
  if (!asks.length || asks.some(row => row.asked?.kind !== 'judge' || row.asked.head !== head)) {
    throw new RouteRefusal('no unambiguous judge route for this head');
  }
  return asks;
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

function verify(route, head, writer) {
  if (!sessionId.test(writer)) throw new RouteRefusal('the verdict names no native judge session');
  const table = loadTable();
  const registry = JSON.parse(readFileSync(new URL('../lanes/lanes.json', import.meta.url), 'utf8'));
  const rank = cls => table.classes.indexOf(cls);
  const trust = decide(table, {}, { kind: 'judge', phase: 'first', delta_class: 'trust', head }, registry);
  const asks = routeAsks(route, head);
  const sessions = nativeJudgeSessions(route);
  if (!sessions.has(writer) || asks.some(row => row.tool_use_id || (row.session && !sessions.has(row.session)))) {
    throw new RouteRefusal('the route has an unresolved judge run or does not bind to the verdict session');
  }
  const ranks = [rank(trust.class), ...asks.map(row => rank(row.class))];
  const deep = rank('deep');
  if (deep < 0 || ranks.includes(-1) || ranks[0] < deep) throw new RouteRefusal('the required route class is unreadable');
  const required = Math.max(...ranks);
  const projectDirs = readdirSync(projects, { withFileTypes: true }).filter(entry => entry.isDirectory())
    .map(entry => join(projects, entry.name)).map(path => ({ path, files: new Set(readdirSync(path)) }));
  for (const session of sessions) {
    for (const model of effectiveModels(session, projectDirs)) {
      if (!aliasOfModel(table, model)) throw new RouteRefusal('the effective model does not belong to the native judge lane');
      const effective = rank(classOfModel(table, model, registry));
      if (effective < 0) throw new RouteRefusal('a judge transcript has an unrecognized effective model');
      if (effective < required) {
        throw new RouteRefusal(`effective model ${model} is below the required ${table.classes[required]} route class`);
      }
    }
  }
}

try {
  verify(...process.argv.slice(2));
} catch (error) {
  const reason = error instanceof RouteRefusal ? error.message : 'the route ledger, launch record or transcript could not be read';
  process.stdout.write(`judge route refused: ${reason}.\n`);
  process.exitCode = 2;
}
