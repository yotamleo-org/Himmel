#!/usr/bin/env node
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { chainLogPaths, readDenyRows } from './worker-digest/chain-incidents.mjs';
import { GUARD_FP_VERDICT, REACTION_WINDOW, denyCalls, findTranscripts, guardFpFromRows } from './worker-digest/tool-health.mjs';

export const WINDOW_DAYS = 7;
export const SAMPLES = 5;
export const LABEL = 'guard-fp-tuning';
const TABLE_ROWS = 20;
const VALUE_FLAGS = new Set(['--epic', '--now', '--log', '--claude-dir', '--repo']);
const HERE = dirname(fileURLToPath(import.meta.url));

const WORDS = (list) => new Set(list.split(/\s+/).filter(Boolean));
const KNOWN_TOOLS = WORDS(`ls cat head tail grep rg find sed awk sort uniq wc cut tr echo printf cd pwd mkdir rm cp mv touch chmod chown ln stat file du df ps kill sleep date env
  export test true false xargs tee diff patch tar gzip gunzip zip unzip curl wget ssh scp rsync sshpass mysql psql sqlite3 redis-cli git gh npm npx pnpm yarn bun node deno python
  python3 pip pip3 pytest cargo go make cmake docker kubectl helm terraform bash sh zsh fish jq yq timeout nohup systemctl journalctl brew apt apt-get sudo base64 openssl gpg tmux
  screen vim nano code claude codex jira shellcheck gitleaks node-gyp tsc eslint prettier vitest jest which type command source read set unset exec nl od xxd realpath dirname
  basename mktemp readlink Read Write Edit MultiEdit Glob Grep NotebookEdit WebFetch WebSearch Task Agent`);
const SUBCOMMANDS = {
  git: WORDS('log status diff show add commit push pull fetch checkout switch branch merge rebase reset stash worktree clone remote tag rev-parse rev-list ls-files ls-tree grep blame config apply cherry-pick restore init describe mv rm clean bisect reflog submodule archive'),
  npm: WORDS('install ci run test publish audit ls outdated update uninstall exec start build view pack'),
  pnpm: WORDS('install add run test build remove update exec'),
  yarn: WORDS('install add run test build remove upgrade'),
  bun: WORDS('install add run test build remove update x'),
  gh: WORDS('pr issue run api repo release workflow auth label'),
  docker: WORDS('ps run build exec logs images pull push compose stop rm start inspect'),
  kubectl: WORDS('get describe apply delete logs exec rollout'),
  cargo: WORDS('build test run check clippy fmt doc'),
  systemctl: WORDS('status start stop restart enable disable reload'), // t13b-ok: allowlist data word, not a service
};

export function shape(command) {
  let s = String(command ?? '').trim();
  while (/^cd\s+\S+\s*(?:&&|;)\s*/.test(s)) s = s.replace(/^cd\s+\S+\s*(?:&&|;)\s*/, '');
  if (/^[A-Za-z_][A-Za-z0-9_]*=/.test(s)) return '(env-assignment)';
  const words = s.split(/\s+/).filter(Boolean);
  const first = (words[0] ?? '').split('/').pop();
  if (/^mcp__/.test(words[0] ?? '')) return 'mcp-tool';
  if (!KNOWN_TOOLS.has(first)) return '(other)';
  return SUBCOMMANDS[first]?.has(words[1]) ? `${first} ${words[1]}` : first;
}

export const windowOf = (now, days = WINDOW_DAYS) => ({
  firstDay: new Date(now - (days - 1) * 86400000).toISOString().slice(0, 10),
  lastDay: new Date(now).toISOString().slice(0, 10),
});

const callCommand = (name, input) => {
  if (!input || typeof input !== 'object') return '';
  const body = input.command || input.file_path || input.path || input.pattern || '';
  return name === 'Bash' ? String(body) : `${name} ${body}`;
};

export function sampleShapes(denies, member, transcripts, limit = SAMPLES) {
  const wanted = [...denies].filter(([, d]) => d.members.has(member)).sort((a, b) => (a[1].ts < b[1].ts ? 1 : -1)).map(([id]) => id);
  const want = new Set(wanted), found = new Map();
  for (const files of transcripts.values()) {
    for (const file of files) {
      let text; try { text = readFileSync(file, 'utf8'); } catch { continue; }
      for (const line of text.split('\n')) {
        if (!line.includes('"tool_use"') || ![...want].some((id) => line.includes(id))) continue;
        let e; try { e = JSON.parse(line); } catch { continue; }
        if (!Array.isArray(e?.message?.content)) continue;
        for (const b of e.message.content) if (b?.type === 'tool_use' && want.has(b.id) && !found.has(b.id)) found.set(b.id, callCommand(b.name, b.input));
      }
    }
  }
  const counts = new Map();
  for (const id of wanted) {
    if (!found.has(id)) continue;
    const key = shape(found.get(id));
    counts.set(key, (counts.get(key) ?? 0) + 1);
  }
  return [...counts].sort((x, y) => y[1] - x[1]).slice(0, limit).map(([key, n]) => `${key} (${n} refused)`);
}

const pct = (r) => (r === null || r === undefined ? 'n/a' : `${Math.round(r * 100)}%`);

export function renderTable(report) {
  const head = ['guard', 'refusals', 'joined', 'reached-anyway', 'no-write-verb', 'verdict'];
  const rows = report.guards.slice(0, TABLE_ROWS).map((g) => [g.member, g.refusals, g.joined, pct(g.reached_anyway_rate), pct(g.no_write_verb_rate), g.verdict === 'harmful' ? 'FLAG' : 'keep']);
  const width = head.map((h, i) => Math.max(h.length, ...rows.map((r) => String(r[i]).length)));
  const fmt = (r) => r.map((c, i) => String(c).padEnd(width[i])).join('  ').trimEnd();
  const omitted = report.guards.length - rows.length;
  return [fmt(head), ...rows.map(fmt), ...(omitted > 0 ? [`(${omitted} more guards not shown; only flagged guards are filed)`] : [])].join('\n');
}

const stem = (member) => member.replace(/\.sh$/, '');

export function ticketBody(g, samples, window, epic = null) {
  const t = GUARD_FP_VERDICT;
  const nw = g.no_write_verb_rate === null ? '' : `, ${pct(g.no_write_verb_rate)} of the refused Bash commands matched no write verb`;
  return [
    '## Impact',
    `\`${g.member}\` refused ${g.refusals} calls in the week ${window.firstDay} to ${window.lastDay}, and ${pct(g.reached_anyway_rate)} of the joined refusals were followed by a reshaped or switched-tool call that went through${nw}. That is the signature of a guard that costs turns without stopping anything.`,
    '## What',
    `Tune \`${g.member}\` so the refused shapes below pass when they are read-only or otherwise harmless, with deny controls proving its real target still refuses. The weekly guard false-positive eval files this ticket; it never edits a guard.`,
    '## Why',
    `The weekly eval flags a guard at ${t.minRefusals}+ refusals, ${t.minJoined}+ refusals joined to a transcript, a reached-anyway share of ${pct(t.minReachedAnywayRate)}+ and, for write guards, a no-write-verb share of ${pct(t.minNoWriteVerbRate)}+. ${epic ? `Part of epic ${epic}.` : ''}`,
    '## Plan',
    `1. Read the refused command shapes below (first command word only; the full commands stay in the local transcripts) and the guard's rule that matched.`,
    `2. Add the passing shapes to the guard's allow path with a RED row on main, GREEN on the branch.`,
    '3. Add a deny control for each protection the guard keeps.',
    '## DoD',
    `- The sampled false-positive shapes pass; every deny control still refuses; the next weekly eval no longer flags \`${g.member}\`.`,
    '## Proof',
    'RED-then-GREEN rows from the guard suite, and the next weekly eval output.',
    'Metric: guard_denials_24h',
    '## Agent detail',
    `Writes: the guard \`${g.member}\` and its paired test. Hook edit: maintainer-hooks profile.`,
    '',
    `Numbers (${window.firstDay} to ${window.lastDay}): refusals ${g.refusals}, joined ${g.joined}, reached anyway ${g.reached_anyway} (${pct(g.reached_anyway_rate)}; reshaped ${g.reshaped}, switched tool ${g.switched_tool}), stopped ${g.stopped}, no-write-verb ${pct(g.no_write_verb_rate)}.`,
    '',
    `Most refused command shapes (${samples.length}; arguments are never sent to Jira):`,
    '',
    '```',
    ...(samples.length ? samples : ['(none recoverable from the transcripts)']),
    '```',
  ].join('\n');
}

export function commentBody(g, samples, window) {
  return [
    `Weekly guard false-positive eval, ${window.firstDay} to ${window.lastDay}: \`${g.member}\` is flagged again.`,
    '',
    `Refusals ${g.refusals}, joined ${g.joined}, reached anyway ${pct(g.reached_anyway_rate)}, no-write-verb ${pct(g.no_write_verb_rate)}.`,
    '',
    `Most refused command shapes (${samples.length}; arguments are never sent to Jira):`,
    '',
    '```',
    ...(samples.length ? samples : ['(none recoverable from the transcripts)']),
    '```',
  ].join('\n');
}

export function jiraRunner(env, repoRoot) {
  const stub = (env.GUARD_FP_JIRA || '').trim();
  let cmd, base;
  if (stub) { cmd = stub; base = []; } else {
    let primary = repoRoot;
    try { primary = dirname(execFileSync('git', ['-C', HERE, 'rev-parse', '--path-format=absolute', '--git-common-dir'], { encoding: 'utf8' }).trim()); } catch { primary = repoRoot; }
    cmd = process.execPath; base = [join(primary, 'scripts', 'jira', 'dist', 'index.js')];
  }
  return (args) => execFileSync(cmd, [...base, ...args], { env, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'], timeout: 120000 });
}

function failReason(e) {
  const lines = String(e.stderr ?? '').split('\n').map((l) => l.trim()).filter(Boolean);
  const line = lines.findLast((l) => /\brefused\b/.test(l)) ?? lines.at(-1) ?? `ticket command failed (${e.signal ?? e.code ?? e.status ?? 'no error text'})`;
  return line
    .replace(/[\x00-\x1f\x7f]/g, ' ')
    .replace(/(?:\b(?:Bearer|Basic)\s|(?:cookie|session[_-]?id|authorization|password|passwd|secret|token|api[_-]?key)["']?\s*[=:]).*/i, '<token>')
    .replace(/\beyJ[\w-]*\.[\w-]+\.[\w-]+|\bAKIA[0-9A-Z]{16}\b/g, '<token>')
    .replace(/\S*[/\\]\S*/g, '<path>')
    .replace(/\b(?:gh[pousr]_|github_pat_|sk-|xox[a-z]-)\S+|[A-Za-z0-9_+=-]{32,}/g, '<token>')
    .slice(0, 500);
}

export function findOpenTicket(jira, member, project = null) {
  const phrase = `"\\"${stem(member)}\\""`;
  const out = jira(['list', '--jql', `${project ? `project = ${project} AND ` : ''}statusCategory != Done AND (summary ~ ${phrase} OR (labels = ${LABEL} AND text ~ ${phrase})) ORDER BY created DESC`, '--limit', '5']);
  const first = out.split('\n').map((l) => l.split('\t')[0].trim()).find((k) => /^[A-Z][A-Z0-9]*-\d+$/.test(k));
  return first ?? null;
}

export function evaluate(env, { repoRoot = null, claudeDir, logs = null, now = Date.now(), days = WINDOW_DAYS } = {}) {
  const window = windowOf(now, days);
  const files = logs?.length ? logs : chainLogPaths(env, repoRoot, window).run;
  const { rows, unreadable, readable } = readDenyRows(files, window);
  if (readable === 0) return { state: 'absent', logs_unreadable: unreadable, window };
  const report = guardFpFromRows(rows, { claudeDir, ...window });
  const denies = denyCalls(rows, window);
  const sessions = [...new Set([...denies.values()].map((d) => d.session).filter((s) => typeof s === 'string'))];
  return { ...report, window, logs_unreadable: unreadable, denies_map: denies, sessions_list: sessions };
}

export function unknownArg(argv) {
  for (let i = 0; i < argv.length; i++) {
    if (VALUE_FLAGS.has(argv[i])) {
      if (argv[i + 1] === undefined || argv[i + 1].startsWith('--')) return `${argv[i]} (missing value)`;
      i++;
    } else if (argv[i] !== '--dry-run') return argv[i];
  }
  return null;
}

function main(argv, env) {
  const bad = unknownArg(argv);
  if (bad !== null) { console.error(`guard-fp-eval: unknown argument: ${bad}`); return 1; }
  const flag = (n) => argv.includes(n);
  const val = (n) => { const i = argv.indexOf(n); return i >= 0 ? argv[i + 1] : null; };
  const dry = flag('--dry-run');
  const epic = val('--epic') ?? env.GUARD_FP_EPIC ?? null;
  const now = val('--now') ? Date.parse(val('--now')) : Date.now();
  if (Number.isNaN(now)) { console.error('guard-fp-eval: --now must be an ISO timestamp'); return 1; }
  const logs = argv.flatMap((a, i) => (a === '--log' ? [argv[i + 1]] : []));
  const claudeDir = val('--claude-dir') ?? env.CLAUDE_CONFIG_DIR ?? join(env.HOME || homedir(), '.claude');
  const repoRoot = val('--repo') ?? env.HIMMEL_REPO ?? null;

  const r = evaluate(env, { repoRoot, claudeDir, logs, now });
  const w = r.window;
  console.log(`guard-fp-eval ${dry ? '(dry-run) ' : ''}${w.firstDay} to ${w.lastDay}; flag at refusals>=${GUARD_FP_VERDICT.minRefusals}, joined>=${GUARD_FP_VERDICT.minJoined}, reached-anyway>=${pct(GUARD_FP_VERDICT.minReachedAnywayRate)}, no-write-verb>=${pct(GUARD_FP_VERDICT.minNoWriteVerbRate)}; reaction window ${REACTION_WINDOW} calls`);
  if (r.state === 'absent') { console.log(`no hook-runs log was readable (unreadable: ${r.logs_unreadable}); nothing evaluated`); return 3; }
  console.log(`${r.denies} refusals, ${r.joined} joined to a transcript, ${r.guards.length} guards`);
  if (r.guards.length) console.log(renderTable(r));

  const flagged = r.guards.filter((g) => g.verdict === 'harmful');
  if (!flagged.length) { console.log('no guard flagged; nothing to file'); return 0; }

  const project = env.JIRA_PROJECT_KEY || null;
  if (!dry && !project) { console.error('guard-fp-eval: JIRA_PROJECT_KEY is not set; a live run needs it so the open-ticket search stays in one project'); return 2; }
  const transcripts = findTranscripts(r.sessions_list, claudeDir);
  const jira = jiraRunner(env, repoRoot);
  let failed = 0;
  const scratch = mkdtempSync(join(env.TMPDIR || tmpdir(), 'guard-fp-eval-'));
  try {
    for (const g of flagged) {
      const samples = sampleShapes(r.denies_map, g.member, transcripts);
      console.log(`\nFLAGGED ${g.member}: refusals ${g.refusals}, joined ${g.joined}, reached-anyway ${pct(g.reached_anyway_rate)}, no-write-verb ${pct(g.no_write_verb_rate)}`);
      samples.forEach((s, i) => console.log(`  shape ${i + 1}: ${s}`));
      let existing = null, searchNote = '';
      try { existing = findOpenTicket(jira, g.member, project); } catch (e) { searchNote = ` (open-ticket search failed: ${failReason(e)})`; console.log(`  FAIL ${g.member}: ${searchNote.trim()}`); failed++; if (!dry) continue; }
      const body = join(scratch, `${stem(g.member)}.md`);
      if (existing) {
        console.log(`  ${dry ? 'DRY would comment on' : 'commenting on'} ${existing}`);
        if (dry) continue;
        writeFileSync(body, commentBody(g, samples, w));
        try { jira(['comment', existing, '--comment-file', body]); console.log(`  commented on ${existing}`); } catch (e) { console.log(`  FAIL comment on ${existing}: ${failReason(e)}`); failed++; }
      } else {
        const title = `Safety & enforcement: ${stem(g.member)} refuses ${g.refusals} calls a week and is worked around`;
        console.log(`  ${dry ? 'DRY would file' : 'filing'} "${title}" ${epic ? `under ${epic}` : 'as a standalone ticket'}${searchNote}`);
        if (dry) continue;
        writeFileSync(body, ticketBody(g, samples, w, epic));
        try {
          const out = jira(['create', '--type', 'Task', '--title', title, '--desc-file', body, ...(epic ? ['--parent', epic, '--labels', LABEL] : ['--labels', `${LABEL},standalone`]), '--sector', 'Safety & enforcement', '--new-reason', `the weekly guard false-positive eval found no open ticket naming ${stem(g.member)}`]);
          console.log(`  filed ${(out.match(/[A-Z][A-Z0-9]*-\d+/) ?? ['(key not printed)'])[0]}`);
        } catch (e) { console.log(`  FAIL create: ${failReason(e)}`); failed++; }
      }
    }
  } finally { rmSync(scratch, { recursive: true, force: true }); }
  return failed ? 4 : 0;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) process.exit(main(process.argv.slice(2), process.env));
