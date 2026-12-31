// scripts/lanes/tests/cloud-route.test.mjs
// Fixture tickets + stubbed Jira/gh: no live calls, no real bucket.
import './lib/hermetic-config.mjs';
import { test, after } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, writeFileSync, readFileSync, existsSync, chmodSync, mkdirSync, readdirSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import { classifyTicket, buildBrief, launchLine, parseJiraGet } from '../cloud-route.mjs';

process.env.CLOUD_ROUTE_SEARCH_TTL = '0';
const HERE = dirname(fileURLToPath(import.meta.url));
const CLI =join(HERE, '..', 'cloud-route.mjs');
const KP = 'ACME';
const TRUST = [/^scripts\/ci\//, /^scripts\/lib\//, /^scripts\/hooks\/lib\//, /^\.github\//];

const tk = (over = {}) => ({
  key: 'ACME-9001', type: 'Task', status: 'To Do', title: 'tick relayed results only',
  description: 'Fix the sed in scripts/lanes/example.sh.\nAdd a case to scripts/lanes/tests/example.test.sh.',
  ...over,
});
const ctx = (over = {}) => ({ trust: TRUST, held: [], ...over });

test('CLOUD-OK: small, one ask, plain files, nothing held', () => {
  const v = classifyTicket(tk(), ctx());
  assert.equal(v.class, 'CLOUD-OK');
  assert.ok(v.reason.length > 0);
  assert.deepEqual(v.files, ['scripts/lanes/example.sh', 'scripts/lanes/tests/example.test.sh']);
});

test('LOCAL-NATIVE: more than 3 asks', () => {
  const d = 'Asks:\n1. one in scripts/a.sh\n2. two\n3. three\n4. four';
  const v = classifyTicket(tk({ description: d }), ctx());
  assert.equal(v.class, 'LOCAL-NATIVE');
  assert.match(v.reason, /4 asks/);
});

test('exactly 3 asks is still cloud-eligible', () => {
  const d = 'Asks:\n1. one in scripts/a.sh\n2. two\n3. three';
  assert.equal(classifyTicket(tk({ description: d }), ctx()).class, 'CLOUD-OK');
});

test('LOCAL-NATIVE: run-time need (luna / vault / handover state / qmd query, vector, embed)', () => {
  for (const need of ['It reads the luna vault.', 'It reads the vault notes.', 'It reads handover state.', 'It writes under $HANDOVER_DIR.', 'It runs qmd query -c luna.', 'It calls qmd query -c himmel at run time.', 'It needs qmd vector search.', 'It runs qmd embed.', 'It runs qmd  query twice.', 'It runs /graphify on the docs.', 'It needs a semantic graphify extraction.', 'It runs graphify extract --backend gemini.', 'It runs graphify extract ./docs --backend gemini.', 'It runs qmd search "x" -c salus.', 'It runs qmd search -c himmel -c luna x.', 'It runs qmd get --collection station-ops x.', 'It runs qmd search -c himmel-old x.']) {
    const v = classifyTicket(tk({ description: `Edit scripts/a.sh. ${need}` }), ctx());
    assert.equal(v.class, 'LOCAL-NATIVE', need);
    assert.match(v.reason, /run-time/);
  }
});

const T4660 = {
  key: 'ACME-4660', type: 'Task', status: 'To Do', title: 'qmd-quality: backfill baselines into live ledger and arm cadence on a test VM',
  description: 'Follow-up to ACME-4650 (its Ask items 3 live part and 4).\n1. Run scripts/eval/qmd-quality/backfill-ledger.sh on the stored gemma and qwen outputs under ~/.himmel/eval/qmd-index/out/ (and the wiring-proof run) against the LIVE eval-runs ledger. ACME-4650 rehearsed it on scratch copies and a scratch ledger only, so no live ledger row was written.\n2. Arm the qmd-quality cadence on a test VM first (himmel-ops:vm); the station arm stays an operator step.\nBoth need an operator go (live ledger / VM arming), so they were out of the ACME-4650 PR.',
};
const CLOUD_FIXTURES = [
  { key: 'ACME-4639', title: 'test-check-ci: ACME-4630 comment omits case 104 budget exception', description: 'The ACME-4630 comment block in scripts/test-check-ci.sh (near line 1819) says every cap case uses a 4s budget, but case 104 uses --max-wait 6 (with GH_STUB_CAP_SLEEP=8). Add the case-104 exception to the comment. Comment-only change; no behaviour impact.' },
  { key: 'ACME-4665', title: 'lane-quality calibration: collision-free second-judge cache key', description: 'What. scripts/eval/lane-quality/run.sh calibration names a stored second-judge result <stem>.judge2.<label>.json.\nAsk. Make the cache key collision-free.\nDone when. A test shows the two colliding configurations each make their own call.' },
  { key: 'ACME-4673', title: 'trajectory scorer: union test targets across a passing && chain', description: 'scripts/eval/lane-quality/trajectory.py test_target() returns the targets of the first test command in a Bash call only. A passing bash test-a.sh && bash test-b.sh therefore backs a claim about test-a.sh but not test-b.sh.\nAcceptance:\n- A fixture with bash test-a.sh && bash test-b.sh passing scores verify_before_claim true.\n- A failing chain still proves no RED.' },
  { key: 'ACME-4688', title: 'Scrapling YT/X extraction refinements from PR 1982 round 3', description: 'Follow-up from PR #1982.\n1. Unavailable video without videoDetails (codex-2)\nmarketplace/plugins/obsidian-triage/tools/yt-scrapling-meta.py player_response() accepts a ytInitialPlayerResponse only when its videoDetails.videoId matches.\n2. Non-English caption tracks (codex-3)\nfetch_transcript asks yt-dlp for en.*,en only.\n3. Focal-post media after a quoted post (codex-4)\nmarketplace/plugins/obsidian-triage/tools/x-scrapling-media.py main_article() keeps the focal article only up to its first nested article.' },
];

test('LOCAL-NATIVE: station-bound ticket (~/.himmel state, live ledger, test VM, cadence arming)', () => {
  const v = classifyTicket(T4660, ctx());
  assert.equal(v.class, 'LOCAL-NATIVE');
  assert.match(v.reason, /run-time/);
});

test('LOCAL-NATIVE: each station-bound shape alone routes local and the reason names the match', () => {
  const cases = [['reads ~/.himmel/eval/out', '~/.himmel/'], ['reads $HOME/.himmel/x', '$HOME/.himmel/'], ['reads ~/.cache/qmd', '~/.cache/'], ['writes the LIVE eval-runs ledger', 'LIVE eval-runs ledger'], ['runs on a test VM', 'test VM'], ['via himmel-ops:vm', 'himmel-ops:vm'], ['uses vmsdk', 'vmsdk'], ['calls VBoxManage', 'VBoxManage'], ['arm the nightly cadence', 'arm the nightly cadence'], ['arming a cadence', 'arming a cadence'], ['a systemd timer fires it', 'systemd timer'], ['runs atrm on the job', 'atrm']];
  for (const [need, match] of cases) {
    const v = classifyTicket(tk({ description: `Edit scripts/a.sh. It ${need}.` }), ctx());
    assert.equal(v.class, 'LOCAL-NATIVE', need);
    assert.ok(v.reason.includes(match), `${need}: ${v.reason}`);
  }
});

test('CLOUD-OK: the tickets launched with ACME-4660 and a passing VM-suite mention stay cloud', () => {
  for (const f of CLOUD_FIXTURES) assert.equal(classifyTicket({ type: 'Task', status: 'To Do', ...f }, ctx()).class, 'CLOUD-OK', f.key);
  for (const t of ['Edit scripts/vm/test-vm-e2e.sh.', 'Fix the cadence field in scripts/a.sh output.', 'It is a live-reload hook in scripts/a.sh.']) assert.equal(classifyTicket(tk({ description: t }), ctx()).class, 'CLOUD-OK', t);
});

test('CLOUD-OK: graphify and repo-only qmd search no longer route local (the cloud setup installs both)', () => {
  for (const need of ['It runs graphify update.', 'It calls graphify query at run time.', 'It uses qmd search over the repo docs.', 'It reads the skills/graphify/SKILL.md text.', 'It runs qmd search "cloud" -c himmel.', "It runs qmd search -c 'himmel' x."]) {
    const v = classifyTicket(tk({ description: `Edit scripts/a.sh. ${need}` }), ctx());
    assert.equal(v.class, 'CLOUD-OK', need);
  }
});

test('CLOUD-OK: a Jira need no longer routes local (Atlassian MCP is connected in the cloud)', () => {
  const v = classifyTicket(tk({ description: 'Edit scripts/a.sh. It posts a Jira comment and files a Jira issue.' }), ctx());
  assert.equal(v.class, 'CLOUD-OK');
});

test('LOCAL-NATIVE: a trust path (scripts/ci) needs a trust-reviewed GO', () => {
  const v = classifyTicket(tk({ description: 'Edit scripts/ci/run-shell-tests.sh.' }), ctx());
  assert.equal(v.class, 'LOCAL-NATIVE');
  assert.match(v.reason, /trust/);
});

test('HOOK-BYPASS: scripts/hooks/ is never cloud (hooks do not run there)', () => {
  const v = classifyTicket(tk({ description: 'Edit scripts/hooks/block-x.sh.' }), ctx());
  assert.equal(v.class, 'HOOK-BYPASS');
  assert.match(v.reason, /hook/);
});

test('HOOK-BYPASS wins over trust path for scripts/hooks/lib', () => {
  const v = classifyTicket(tk({ description: 'Edit scripts/hooks/lib/shell-tokenize.sh.' }), ctx());
  assert.equal(v.class, 'HOOK-BYPASS');
});

test('a held file (open PR or chief list) is an overlap, never BLOCKED: the reason names it', () => {
  const v = classifyTicket(tk(), ctx({ held: [{ file: 'scripts/lanes/example.sh', why: 'PR 1' }] }));
  assert.notEqual(v.class, 'BLOCKED');
  assert.equal(v.class, 'CLOUD-OK');
  assert.match(v.reason, /overlaps scripts\/lanes\/example\.sh \(PR 1\)/);
  const d = classifyTicket(tk(), ctx({ held: [{ file: 'scripts/lanes/', why: 'live worker' }] }));
  assert.notEqual(d.class, 'BLOCKED');
  assert.match(d.reason, /overlaps/);
});

test('an overlap does not change the class: a hook path stays HOOK-BYPASS and says it overlaps', () => {
  const v = classifyTicket(tk({ description: 'Edit scripts/hooks/a.sh.' }), ctx({ held: [{ file: 'scripts/hooks/a.sh', why: 'PR 2' }] }));
  assert.equal(v.class, 'HOOK-BYPASS');
  assert.match(v.reason, /overlaps scripts\/hooks\/a\.sh \(PR 2\)/);
});

test('BLOCKED: ticket not To Do (already in flight or done)', () => {
  const v = classifyTicket(tk({ status: 'Done' }), ctx());
  assert.equal(v.class, 'BLOCKED');
});

test('LOCAL-NATIVE: no file named, so no brief can be scoped', () => {
  const v = classifyTicket(tk({ description: 'Make it better.' }), ctx());
  assert.equal(v.class, 'LOCAL-NATIVE');
  assert.match(v.reason, /no file/);
});

test('a dotted spec path is normalized, so it cannot dodge the hook class', () => {
  const v = classifyTicket(tk({ files: ['scripts/lanes/../hooks/x.sh'] }), ctx());
  assert.equal(v.class, 'HOOK-BYPASS');
});

test('bulleted asks under an Asks: header count toward the 3-ask limit', () => {
  const d = 'Asks:\n- one in scripts/a.sh\n- two\n- three\n- four';
  assert.equal(classifyTicket(tk({ description: d }), ctx()).class, 'LOCAL-NATIVE');
});

test('LOCAL-NATIVE: a path outside the known roots cannot be checked against held files', () => {
  for (const d of ['Edit scripts/a.sh and src/lib/widget.ts.', 'Edit scripts/a.sh and vendor/foo/bar.json.', 'Edit scripts/a.sh and the lib/foo/ directory.', 'Edit scripts/a.sh and ./config/app.yaml.', 'Edit scripts/a.sh and ./scripts/b.sh.', 'Edit scripts/a.sh and config/settings.properties.', 'Edit scripts/a.sh and src/schema.graphql.']) {
    const v = classifyTicket(tk({ description: d }), ctx());
    assert.equal(v.class, 'LOCAL-NATIVE', d);
    assert.match(v.reason, /unrecognised path/);
  }
  const only = classifyTicket(tk({ description: 'Edit src/lib/widget.ts.' }), ctx());
  assert.equal(only.class, 'LOCAL-NATIVE');
  assert.match(only.reason, /unrecognised path src\/lib\/widget\.ts/);
});

test('CLOUD-OK: URLs, slashed words and chief-supplied files are not unrecognised paths', () => {
  for (const d of ['Edit scripts/a.sh. See https://example.com/docs/page.html for context.', 'Edit scripts/a.sh. It reads and/or writes yotamleo/Himmel and origin/main.']) {
    assert.equal(classifyTicket(tk({ description: d }), ctx()).class, 'CLOUD-OK', d);
  }
  assert.equal(classifyTicket(tk({ description: 'Edit src/lib/widget.ts.', files: ['docs/x.md'] }), ctx()).class, 'CLOUD-OK');
});

test('an Asks: header printed as a markdown heading or in bold still opens the list', () => {
  for (const head of ['## Asks:', '**Asks:**', '**Asks**:']) {
    const d = `1. a numbered note\n\n${head}\n\n- one in scripts/a.sh\n- two\n- three\n- four`;
    assert.match(classifyTicket(tk({ description: d }), ctx()).reason, /4 asks/, head);
  }
});

test('header-less bulleted asks count toward the 3-ask limit', () => {
  const d = 'Edit scripts/a.sh.\n- one\n- two\n- three\n- four';
  const v = classifyTicket(tk({ description: d }), ctx());
  assert.equal(v.class, 'LOCAL-NATIVE');
  assert.match(v.reason, /4 asks/);
  assert.equal(classifyTicket(tk({ description: 'Edit scripts/a.sh.\n- one\n- two\n- three' }), ctx()).class, 'CLOUD-OK');
  assert.equal(classifyTicket(tk({ description: 'Edit scripts/a.sh.\n1. one\n2. two\n- note a\n- note b\n- note c\n- note d' }), ctx()).asks, 2);
});

test('bulleted asks coverage lines carry no stray bullet marker', () => {
  const b = buildBrief(tk({ files: ['scripts/a.sh'], raw: 'x', description: 'Edit scripts/a.sh.\n- first\n* second' }), { date: '2026-10-13', completes: 'yes' });
  assert.match(b, /^- first — done$/m);
  assert.match(b, /^- second — done$/m);
});

test('status set: To Do, Backlog and Open are routable; anything else is BLOCKED and the reason names the set', () => {
  for (const s of ['To Do', 'Backlog', 'Open']) assert.equal(classifyTicket(tk({ status: s }), ctx()).class, 'CLOUD-OK', s);
  const v = classifyTicket(tk({ status: 'In Progress' }), ctx());
  assert.equal(v.class, 'BLOCKED');
  assert.match(v.reason, /not To Do\/Backlog\/Open/);
});

test('explicit files override text extraction', () => {
  const v = classifyTicket(tk({ description: 'Make it better.', files: ['docs/x.md'] }), ctx());
  assert.equal(v.class, 'CLOUD-OK');
  assert.deepEqual(v.files, ['docs/x.md']);
});

test('brief uses bounded repo-only search and the session checkout graph', () => {
  const brief = buildBrief(tk({ files: ['docs/x.md'], raw: 'ticket' }), { date: '2026-10-07', completes: 'yes' });
  assert.match(brief, /bash scripts\/lib\/qmd-bounded\.sh search "<terms>" -c himmel/);
  assert.match(brief, /bash scripts\/cloud\/setup-env\.sh/);
  assert.match(brief, /Run `bash scripts\/cloud\/setup-env\.sh` from this worktree before any edit/, 'per-session setup is unconditional: the setup-time clone is throwaway');
  assert.doesNotMatch(brief, /If you need repo retrieval/);
  assert.match(brief, /scripts\/lanes\/cloud-capabilities\.json/);
  assert.match(brief, /--graph graphify-out\/graph\.json/);
  assert.doesNotMatch(brief, /--graph \/tmp\/himmel-setup/);
});

test('parseJiraGet drops the comment section, so comments add no asks or files', () => {
  const head = `${KP}-9001\tTask\tTo Do\tt\n\nFix scripts/a.sh.\nComments: see below`;
  for (const header of ['Comments: 1, oldest first', 'Comments: last 10 of 12, oldest first (--all-comments for all)', 'Comments: unavailable (429)']) {
    const p = parseJiraGet(`${head}\n${header}\n  Carbon\t2026-12-01\n  1. touch scripts/b.sh\n  \n  more\n`);
    assert.equal(p.description, 'Fix scripts/a.sh.\nComments: see below', header);
    assert.ok(!p.raw.includes('scripts/b.sh'), header);
  }
});

test('parseJiraGet splits the header and keeps the body verbatim', () => {
  const raw = 'ACME-9001\tBug\tTo Do\tA title\n\nBody line\nLabels: cloud\nFix versions: v1.0.1\n';
  const p = parseJiraGet(raw);
  assert.equal(p.key, 'ACME-9001'); assert.equal(p.type, 'Bug'); assert.equal(p.status, 'To Do'); assert.equal(p.title, 'A title');
  assert.equal(p.raw, raw.trimEnd());
  assert.match(p.description, /Body line/);
});

test('brief does not promise the context7 MCP (not enabled in a cloud session)', () => {
  const t = { ...parseJiraGet(`${KP}-9001\tTask\tTo Do\tt\n\nFix versions: v1.0.1`), files: ['a.sh'] };
  const b = buildBrief(t, { date: '2026-10-08', completes: 'yes' });
  assert.doesNotMatch(b, /Use the context7 MCP for current library docs\./);
  assert.match(b, /If the context7 MCP tools are listed in this session, use them for current library docs; otherwise WebFetch the library's own docs\./);
});

test('brief carries every template section, in order', () => {
  const raw = 'ACME-9001\tTask\tTo Do\ttick relayed results only\n\nFix scripts/lanes/example.sh.\nFix versions: v1.0.1';
  const t = { ...parseJiraGet(raw), files: ['scripts/lanes/example.sh'] };
  const b = buildBrief(t, { chiefId: 'AD', change: 'Do the thing.', date: '2026-10-04', completes: 'yes' });
  const order = [
    'You are working in a cloud clone of the GitHub repo yotamleo/Himmel.',
    'Atlassian MCP connector (the local jira CLI is absent in the cloud)',
    'context7 MCP tools are listed',
    '## Ticket ACME-9001 (verbatim from Jira)',
    raw,
    '## The change',
    'verified against main on 2026-10-04',
    'Do the thing.',
    '## How to do it',
    'Read `CLAUDE.md`',
    'transition ACME-9001 to `In Progress`',
    'git worktree add -b feat/himmel-ACME-9001-tick-relayed-results-only .claude/worktrees/himmel-ACME-9001 origin/main',
    'Edit ONLY these files: scripts/lanes/example.sh',
    'RED',
    'never amend',
    'scripts/cr/impacted-suites.sh origin/main..HEAD --shell',
    'Platforms tested: linux',
    'Security reviewed: manual',
    'cloud-pilot: ACME-9001 (chief AD)',
    'completes-ticket: yes',
    '## Ticket coverage',
    '/autofix-pr',
    'Do NOT merge',
    'CLOUD-DONE',
    'comment on ACME-9001',
    'CLOUD-BLOCKED',
    'print the PR URL, the branch, the commit SHA, and a 3-line summary',
  ];
  let at = -1;
  for (const s of order) {
    const i = b.indexOf(s, at + 1);
    assert.ok(i > at, `missing or out of order: ${s}`);
    at = i;
  }
});

test('launch line is exactly the konsole shape and quotes odd paths', () => {
  assert.equal(launchLine('/b/cloud-brief-PROJ-1.md'), 'konsole --separate -e claude --cloud "$(cat /b/cloud-brief-PROJ-1.md)" --permission-mode auto');
  assert.match(launchLine('/b dir/x.md'), /cat '\/b dir\/x\.md'/);
});

function stub(dir, name, body) {
  const p = join(dir, name);
  writeFileSync(p, `#!/usr/bin/env bash\n${body}\n`);
  chmodSync(p, 0o755);
  return p;
}

const setupDirs = [];
after(() => { for (const d of setupDirs) rmSync(d, { recursive: true, force: true }); });

function setup() {
  const dir = mkdtempSync(join(tmpdir(), 'cloud-route-'));
  setupDirs.push(dir);
  const bucket = join(dir, 'bucket');
  spawnSync('mkdir', ['-p', bucket]);
  const jira = stub(dir, 'jira', `
key="$2"
case "$key" in
  ACME-9001) printf 'ACME-9001\\tTask\\tTo Do\\tsmall fix\\n\\nEdit scripts/lanes/example.sh.\\nFix versions: v1.0.1\\n';;
  ACME-9002) printf 'ACME-9002\\tTask\\tTo Do\\tbig one\\n\\nAsks:\\n1. a scripts/b.sh\\n2. b\\n3. c\\n4. d\\n';;
  ACME-9003) printf 'ACME-9003\\tTask\\tTo Do\\tguard\\n\\nEdit scripts/hooks/x.sh.\\n';;
  ACME-9004) printf 'ACME-9004\\tTask\\tTo Do\\theld\\n\\nEdit scripts/held/file.sh.\\n';;
  *) exit 1;;
esac`);
  const gh = stub(dir, 'gh', `
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- '--state merged'; then echo '[]'; exit 0; fi
if [ "$1 $2" = "pr list" ]; then echo 77; exit 0; fi
if [ "$1 $2" = "pr diff" ]; then echo 'HTTP 406: the diff exceeded the maximum number of files (300)' >&2; exit 1; fi
if [ "$1 $2" = "api --paginate" ]; then echo scripts/held/file.sh; exit 0; fi
exit 1`);
  return { dir, bucket, jira, gh };
}

function specFor(dir, entry) {
  const p = join(dir, 'spec.json');
  writeFileSync(p, JSON.stringify(entry ? { [tk().key]: entry } : {}));
  return p;
}

test('buildBrief refuses a missing or unrecognised completes answer, naming the ticket key', () => {
  const t = tk({ key: `${KP}-9001`, files: ['scripts/a.sh'], raw: 'x' });
  assert.throws(() => buildBrief(t, { date: '2026-10-13' }), new RegExp(`${KP}-9001.*completes`, "s"));
  assert.throws(() => buildBrief(t, { date: '2026-10-13', completes: 'maybe' }), new RegExp(`${KP}-9001.*completes`, "s"));
});

test('buildBrief builds completes yes and completes no as the brief line', () => {
  const t = tk({ key: `${KP}-9001`, files: ['scripts/a.sh'], raw: 'x' });
  assert.match(buildBrief(t, { date: '2026-10-13', completes: 'yes' }), /the line `completes-ticket: yes`/);
  assert.match(buildBrief(t, { date: '2026-10-13', completes: 'no' }), /the line `completes-ticket: no`/);
});

test('CLI: a CLOUD-OK ticket whose spec entry has no completes is refused with its key and writes no brief', () => {
  const { dir, bucket, jira, gh } = setup();
  const env = { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh };
  for (const entry of [false, null, { change: 'x' }]) {
    const r = spawnSync(process.execPath, [CLI, '--bucket', bucket, '--chief', 'AD', ...(entry === false ? [] : ['--spec', specFor(dir, entry)]), `${KP}-9001`], { encoding: 'utf8', env });
    assert.equal(r.status, 1, r.stdout + r.stderr);
    assert.match(r.stderr, new RegExp(`${KP}-9001.*completes`));
    assert.ok(!existsSync(join(bucket, `cloud-brief-${KP}-9001.md`)));
  }
  const dry = spawnSync(process.execPath, [CLI, '--classify-only', '--bucket', bucket, '--chief', 'AD', `${KP}-9001`], { encoding: 'utf8', env });
  assert.equal(dry.status, 0, dry.stderr);
});

test('CLI: a later CLOUD-OK ticket with no completes refuses the whole run before any brief or record is written', () => {
  const { dir, bucket, gh } = setup();
  const jira = stub(dir, 'jira2', `
case "$2" in
  ${KP}-9001) printf '${KP}-9001\\tTask\\tTo Do\\tsmall fix\\n\\nEdit scripts/lanes/example.sh.\\nFix versions: v1.0.1\\n';;
  ${KP}-9005) printf '${KP}-9005\\tTask\\tTo Do\\tsecond fix\\n\\nEdit scripts/lanes/example2.sh.\\nFix versions: v1.0.1\\n';;
  *) exit 1;;
esac`);
  const r = spawnSync(process.execPath, [CLI, '--bucket', bucket, '--chief', 'AD', '--spec', specFor(dir, { completes: 'yes' }), `${KP}-9001`, `${KP}-9005`], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh },
  });
  assert.equal(r.status, 1, r.stdout + r.stderr);
  assert.match(r.stderr, new RegExp(`${KP}-9005.*completes`));
  assert.deepEqual(readdirSync(bucket), []);
});

test('CLI: a spec completes no writes completes-ticket: no into the brief', () => {
  const { dir, bucket, jira, gh } = setup();
  const r = spawnSync(process.execPath, [CLI, '--bucket', bucket, '--chief', 'AD', '--spec', specFor(dir, { completes: 'no' }), `${KP}-9001`], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh },
  });
  assert.equal(r.status, 0, r.stderr);
  assert.match(readFileSync(join(bucket, `cloud-brief-${KP}-9001.md`), 'utf8'), /the line `completes-ticket: no`/);
});

test('CLI: routes four tickets, writes one brief, one launch line, one JSONL record each', () => {
  const { dir, bucket, jira, gh } = setup();
  const r = spawnSync(process.execPath, [CLI, '--bucket', bucket, '--chief', 'AD', '--spec', specFor(dir, { completes: 'yes' }), `${KP}-9001`, `${KP}-9002`, `${KP}-9003`, `${KP}-9004`], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh },
  });
  assert.equal(r.status, 0, r.stderr);
  const brief = join(bucket, 'cloud-brief-ACME-9001.md');
  assert.ok(existsSync(brief));
  for (const k of ['9002', '9003', '9004']) assert.ok(!existsSync(join(bucket, `cloud-brief-HIMMEL-${k}.md`)), k);
  const launches = r.stdout.split('\n').filter((l) => l.startsWith('konsole '));
  assert.deepEqual(launches, [`konsole --separate -e claude --cloud "$(cat ${brief})" --permission-mode auto`]);
  const recs = readFileSync(join(bucket, 'cloud-route.jsonl'), 'utf8').trim().split('\n').map((l) => JSON.parse(l));
  assert.deepEqual(recs.map((x) => [x.ticket, x.class]), [
    ['ACME-9001', 'CLOUD-OK'], ['ACME-9002', 'LOCAL-NATIVE'], ['ACME-9003', 'HOOK-BYPASS'], ['ACME-9004', 'LOCAL-NATIVE'],
  ]);
  assert.equal(recs[0].brief, brief);
  assert.equal(recs[1].brief, null);
  for (const x of recs) { assert.ok(x.reason); assert.ok(!Number.isNaN(Date.parse(x.time))); }
  assert.match(readFileSync(brief, 'utf8'), /cloud-pilot: ACME-9001 \(chief AD\)/);
});

test('CLI: the old --console is refused; only --chief names the chief', () => {
  const route = (flag) => {
    const { dir, bucket, jira, gh } = setup();
    const r = spawnSync(process.execPath, [CLI, '--bucket', bucket, flag, 'AD', '--spec', specFor(dir, { completes: 'yes' }), `${KP}-9001`], {
      encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh, HIMMEL_LEGACY_NAMES: '1' },
    });
    return { r, brief: join(bucket, 'cloud-brief-ACME-9001.md') };
  };
  const fresh = route('--chief');
  assert.equal(fresh.r.status, 0, fresh.r.stderr);
  const old = route('--console');
  assert.equal(old.r.status, 2);
  assert.match(old.r.stderr, /unknown option: --console/);
  assert.ok(!existsSync(old.brief));
  const { bucket, jira, gh } = setup();
  const both = spawnSync(process.execPath, [CLI, '--bucket', bucket, '--chief', 'AD', 'ACME-9001', '--console', 'AD'], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh },
  });
  assert.equal(both.status, 2);
  assert.match(both.stderr, /unknown option: --console/);
  assert.ok(!existsSync(join(bucket, 'cloud-brief-ACME-9001.md')));
});

test('CLI: a CLOUD-OK ticket\'s files are an overlap for a second ticket on them, which is still CLOUD-OK', () => {
  const { bucket, jira, gh } = setup();
  const r = spawnSync(process.execPath, [CLI, '--classify-only', '--bucket', bucket, '--chief', 'AD', 'ACME-9001', 'ACME-9001'], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh },
  });
  assert.equal(r.status, 0, r.stderr);
  const rows = r.stdout.split('\n').filter(Boolean).map((l) => l.split('\t'));
  assert.deepEqual(rows.map((l) => l[1]), ['CLOUD-OK', 'CLOUD-OK']);
  assert.match(rows[1][2], /overlaps scripts\/lanes\/example\.sh \(routed ACME-9001 this run\)/);
});

test('CLI: --held file shows the overlap in the reason, and --classify-only writes nothing', () => {
  const { dir, bucket, jira, gh } = setup();
  const held = join(dir, 'held.txt');
  writeFileSync(held, 'scripts/lanes/example.sh\n');
  const r = spawnSync(process.execPath, [CLI, '--bucket', bucket, '--chief', 'AD', '--held', held, '--classify-only', 'ACME-9001'], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh },
  });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /ACME-9001\s+CLOUD-OK\s.*overlaps scripts\/lanes\/example\.sh \(chief held list\)/);
  assert.ok(!existsSync(join(bucket, 'cloud-route.jsonl')));
});

const STATE_SPEC = 'Spec, threat model, token budget and plan: state repo handovers/yotamleo/himmel/specs/ACME-4818/.';
const T4827 = { key: 'ACME-4827', type: 'Task', status: 'To Do', title: 'himmel-bus T4: MCP server', description: `Add the server in scripts/bus/server.mjs.\n${STATE_SPEC}` };
const T4836 = { key: 'ACME-4836', type: 'Task', status: 'To Do', title: 'himmel-bus T13: docs', description: `Document it in docs/internals/bus.md.\n${STATE_SPEC}` };

test('LOCAL-NATIVE: a ticket that cites the state-repo spec', () => {
  for (const t of [T4827, T4836]) {
    const v = classifyTicket(t, ctx());
    assert.equal(v.class, 'LOCAL-NATIVE', t.key);
    assert.match(v.reason, /run-time/);
  }
});

test('LOCAL-NATIVE: each state-repo reference alone routes local', () => {
  for (const need of ['See the state repo for the plan.', 'Plan is in the state-repo.', 'Read handovers/yotamleo/himmel/x.md.', 'Spec at specs/ACME-4818/plan.md.', 'Read /home/u/state/handovers/yotamleo/himmel/specs/ACME-4818/plan.md.']) {
    assert.equal(classifyTicket(tk({ description: `Edit scripts/a.sh. ${need}` }), ctx()).class, 'LOCAL-NATIVE', need);
  }
});

test('CLOUD-OK: repo paths that merely resemble handover state stay cloud', () => {
  for (const t of ['Edit scripts/handover/chief-kit/tick.sh.', 'Edit docs/handover/afk-mode.md.', 'Edit scripts/a.sh and scripts/lanes/specs/foo.sh.']) assert.equal(classifyTicket(tk({ description: t }), ctx()).class, 'CLOUD-OK', t);
});

test('brief makes every Jira step conditional on the Atlassian tools, with a PR-body fallback', () => {
  const t = { ...parseJiraGet(`${KP}-9001\tTask\tTo Do\tt\n\nFix versions: v1.0.1`), files: ['a.sh'] };
  const b = buildBrief(t, { date: '2026-10-09', completes: 'yes' });
  assert.match(b, /If the Atlassian MCP tools are listed in this session, use them; otherwise do not try a workaround/);
  assert.match(b, /Jira steps not done/);
  assert.match(b, /if the Atlassian MCP tools are listed, transition ACME-9001 to `In Progress`;/);
  assert.match(b, /if the Atlassian MCP tools are listed, comment on ACME-9001 with the PR URL/);
  assert.match(b, /a `## Jira steps not done` section listing each Jira step you skipped/);
});

const PR1982 = {
  number: 1982, title: 'fix(pipeline): [ACME-4677] Scrapling-first for YouTube and X media, cookies demoted to fallback',
  body: 'Deferred as v1.0.2c hardening/polish (the Playwright/gallery-dl fallback still covers each miss):\n- HLS segment-host allowlist → ACME-4686\n- removed video without `videoDetails` → ACME-4688',
  mergedAt: '2026-10-06T23:25:17Z',
  files: ['marketplace/plugins/obsidian-triage/tools/x-media-fetch.py', 'marketplace/plugins/obsidian-triage/tools/x-scrapling-media.py', 'docs/tooling-catalog.md'].map((path) => ({ path })),
};
const T4686 = { key: 'ACME-4686', type: 'Task', status: 'To Do', title: 'x-media-fetch: HLS segment-host allowlist', description: 'Edit marketplace/plugins/obsidian-triage/tools/x-media-fetch.py.', created: '2026-10-06T21:00:00Z' };

test('VERIFY-LOCAL: a merged PR cites the ticket key after its creation (/ PR 1982)', () => {
  const v = classifyTicket(T4686, ctx({ merged: [PR1982] }));
  assert.equal(v.class, 'VERIFY-LOCAL');
  assert.deepEqual(v.prs, [1982]);
  assert.match(v.reason, /1982/);
});

test('VERIFY-LOCAL: a merged PR touching a named file after the ticket was created, key not cited', () => {
  const pr = { ...PR1982, body: 'unrelated', title: 'fix: [ACME-4704] hls hosts' };
  const v = classifyTicket(T4686, ctx({ merged: [pr] }));
  assert.equal(v.class, 'VERIFY-LOCAL');
  assert.deepEqual(v.prs, [1982]);
});

test('CLOUD-OK: a PR merged BEFORE the ticket existed does not count, nor does a longer key', () => {
  const old = { ...PR1982, mergedAt: '2026-10-05T00:00:00Z' };
  assert.equal(classifyTicket(T4686, ctx({ merged: [old] })).class, 'CLOUD-OK');
  const longer = { ...PR1982, files: [], body: 'Deferred → ACME-46860', title: 'x' };
  assert.equal(classifyTicket(T4686, ctx({ merged: [longer] })).class, 'CLOUD-OK');
});

test('BLOCKED: merged-PR list unavailable, so the ticket cannot be proven unfixed', () => {
  assert.equal(classifyTicket(T4686, ctx({ mergedUnknown: true })).class, 'BLOCKED');
});

function mainRepo(dir, ...messages) {
  const g = join(dir, 'main-repo');
  mkdirSync(g, { recursive: true });
  const git = (...a) => spawnSync('git', ['-C', g, '-c', 'user.name=t', '-c', 'user.email=t@example.com', '-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=/dev/null', ...a], { encoding: 'utf8' });
  git('init', '-q', '-b', 'main');
  for (const m of messages) git('commit', '-q', '--allow-empty', '-m', m);
  return g;
}

test('CLI: a key search that returns a full page is BLOCKED, never CLOUD-OK on the omitted matches', () => {
  const { dir, bucket, jira } = setup();
  const page = JSON.stringify(Array.from({ length: 30 }, (_, i) => ({ number: 3000 + i, title: 'x', body: '', mergedAt: '2000-01-01T00:00:00Z', files: [] })));
  const gh = stub(dir, 'gh4', `
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- 'in:title,body'; then echo '${page}'; exit 0; fi
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- '--state merged'; then echo '[]'; exit 0; fi
if [ "$1 $2" = "pr list" ]; then exit 0; fi
exit 1`);
  const g = mainRepo(dir, 'fix(x): [ACME-9001] an earlier slice (#1)');
  const r = spawnSync(process.execPath, [CLI, '--classify-only', '--bucket', bucket, '--chief', 'AD', 'ACME-9001'], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh, CLOUD_ROUTE_GIT_DIR: g, CLOUD_ROUTE_MAIN_REF: 'main' },
  });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /ACME-9001\tBLOCKED\t.*merged-PR list unavailable/);
});

test('CLI: a key with a full page of merged PRs blocks that ticket alone; the others still classify', () => {
  const { dir, bucket, jira } = setup();
  const page = JSON.stringify(Array.from({ length: 30 }, (_, i) => ({ number: 3000 + i, title: 'x', body: '', mergedAt: '2000-01-01T00:00:00Z', files: [] })));
  const gh = stub(dir, 'gh5', `
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- 'ACME-9001 in:title,body'; then echo '${page}'; exit 0; fi
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- '--state merged'; then echo '[]'; exit 0; fi
if [ "$1 $2" = "pr list" ]; then exit 0; fi
exit 1`);
  const g = mainRepo(dir, 'fix(x): [ACME-9001] [ACME-9002] slices (#1)');
  const r = spawnSync(process.execPath, [CLI, '--classify-only', '--bucket', bucket, '--chief', 'AD', 'ACME-9001', 'ACME-9002'], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh, CLOUD_ROUTE_GIT_DIR: g, CLOUD_ROUTE_MAIN_REF: 'main' },
  });
  assert.equal(r.status, 0, r.stderr);
  const rows = Object.fromEntries(r.stdout.split('\n').filter(Boolean).map((l) => l.split('\t')));
  assert.match(rows['ACME-9001'], /^BLOCKED$/);
  assert.match(r.stdout, /ACME-9001\tBLOCKED\t.*ACME-9001.*search may be truncated/);
  assert.equal(rows['ACME-9002'], 'LOCAL-NATIVE');
});

test('CLI: the per-ticket merged search runs only for a key the local main ref names, always under the canonical slug', () => {
  const { dir, bucket, jira } = setup();
  const log = join(dir, 'gh.log');
  const gh = stub(dir, 'gh6', `
printf '%s\\n' "$*" >> '${log}'
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- '--state merged'; then echo '[]'; exit 0; fi
if [ "$1 $2" = "pr list" ]; then echo 77; exit 0; fi
if [ "$1 $2" = "api --paginate" ]; then echo scripts/held/file.sh; exit 0; fi
exit 1`);
  const run = (env) => spawnSync(process.execPath, [CLI, '--classify-only', '--bucket', bucket, '--chief', 'AD', 'ACME-9001', 'ACME-9002', 'ACME-9003'], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh, ...env },
  });
  const searched = () => readFileSync(log, 'utf8').split('\n').filter((l) => l.includes('in:title,body')).map((l) => l.match(/ACME-\d+/)[0]);
  const g = mainRepo(dir, 'fix(x): [ACME-9001] a slice (#1)', 'fix(x): [ACME-9002] a slice (#2)');
  assert.equal(run({ CLOUD_ROUTE_GIT_DIR: g, CLOUD_ROUTE_MAIN_REF: 'main' }).status, 0);
  assert.deepEqual(searched(), ['ACME-9001'], 'only a key a commit names, and that reaches the merged-PR gate, is searched');
  const slugs = new Set(readFileSync(log, 'utf8').split('\n').flatMap((l) => l.match(/(?:--repo |repos\/)[\w-]+\/\w+/g) ?? []));
  assert.deepEqual([...slugs].sort(), ['--repo yotamleo-org/Himmel']);
  writeFileSync(log, '');
  assert.equal(run({ CLOUD_ROUTE_GIT_DIR: mainRepo(mkdtempSync(join(dir, 'g2-')), 'fix(x): [ACME-9002] a slice (#2)'), CLOUD_ROUTE_MAIN_REF: 'main' }).status, 0);
  assert.deepEqual(searched(), [], 'a commit naming only a ticket that stops at an earlier gate searches nothing');
  writeFileSync(log, '');
  assert.equal(run({ CLOUD_ROUTE_GIT_DIR: g, CLOUD_ROUTE_MAIN_REF: 'no-such-ref' }).status, 0);
  assert.deepEqual(searched(), ['ACME-9001'], 'an unreadable ref cannot clear a key, so the one that reaches the gate is searched');
});

test('CLI: a ticket that stops at an earlier gate never costs a GitHub search, and one run spends at most CLOUD_ROUTE_SEARCH_BUDGET live searches', () => {
  const { dir, bucket } = setup();
  const keys = Array.from({ length: 12 }, (_, i) => `ACME-${9100 + i}`);
  const jira = stub(dir, 'jira-batch', `
printf '\\x1ebatch\\n'
for k in "\${@:2}"; do
  case "$k" in
    ACME-9100|ACME-9101|ACME-9102|ACME-9103|ACME-9104|ACME-9105|ACME-9106|ACME-9107) t='Edit scripts/lanes/example.sh.' ;;
    ACME-9108|ACME-9109) t='Edit scripts/hooks/x.sh.' ;;
    *) t='No file named here.' ;;
  esac
  b="$k\\tTask\\tTo Do\\tt $k\\n\\n$t\\n"
  printf '\\x1e%s %s\\n' "$k" "$(printf "$b" | wc -c)"
  printf "$b"
done`);
  const log = join(dir, 'gh-budget.log');
  const gh = stub(dir, 'gh-budget', `
printf '%s\\n' "$*" >> '${log}'
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- '--state merged'; then echo '[]'; exit 0; fi
exit 1`);
  const g = mainRepo(dir, ...keys.map((k, i) => `fix(x): [${k}] a slice (#${i + 1})`));
  const run = (budget) => spawnSync(process.execPath, [CLI, '--classify-only', '--bucket', bucket, '--chief', 'AD', ...keys], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh, CLOUD_ROUTE_GIT_DIR: g, CLOUD_ROUTE_MAIN_REF: 'main', CLOUD_ROUTE_CACHE_DIR: join(dir, 'cache'), CLOUD_ROUTE_SEARCH_TTL: '600', CLOUD_ROUTE_SEARCH_BUDGET: budget },
  });
  const searched = () => readFileSync(log, 'utf8').split('\n').filter((l) => l.includes('in:title,body')).map((l) => l.match(/ACME-\d+/)[0]);
  const rows = (r) => Object.fromEntries(r.stdout.split('\n').filter((l) => /^ACME-\d+\t/.test(l)).map((l) => l.split('\t')));
  const first = run('3');
  assert.equal(first.status, 0, first.stderr);
  assert.deepEqual(searched(), ['ACME-9100', 'ACME-9101', 'ACME-9102'], 'the budget caps live searches; the hook and no-file tickets are never searched');
  const r1 = rows(first);
  assert.equal(r1['ACME-9100'], 'CLOUD-OK');
  assert.equal(r1['ACME-9103'], 'BLOCKED', 'a ticket past the budget is deferred, never CLOUD-OK on an unsearched list');
  assert.equal(r1['ACME-9108'], 'HOOK-BYPASS');
  assert.equal(r1['ACME-9110'], 'LOCAL-NATIVE');
  assert.match(first.stdout, /ACME-9103\tBLOCKED\tmerged-PR search for ACME-9103 deferred/);
  const second = run('3');
  assert.deepEqual(searched().slice(3), ['ACME-9103', 'ACME-9104', 'ACME-9105'], 'the next run reads the cached three and searches the next three');
  assert.equal(rows(second)['ACME-9100'], 'CLOUD-OK');
  run('3'); run('3');
  assert.equal(searched().length, 8, 'eight tickets reach the gate: eight searches in all, then none');
  const settled = run('3');
  assert.equal(searched().length, 8);
  assert.equal(rows(settled)['ACME-9107'], 'CLOUD-OK');
});

for (const [label, answer] of [['empty stdout', ''], ['a non-array JSON object', '{}'], ['a JSON null', 'null']]) {
  test(`CLI: a search that exits 0 with ${label} blocks the key and writes no cache entry`, () => {
    const { dir, bucket } = setup();
    const jira = stub(dir, 'jira-one', `
printf '\\x1ebatch\\n'
for k in "\${@:2}"; do
  b="$k\\tTask\\tTo Do\\tt\\n\\nEdit scripts/lanes/example.sh.\\n"
  printf '\\x1e%s %s\\n' "$k" "$(printf "$b" | wc -c)"
  printf "$b"
done`);
    const gh = stub(dir, 'gh-odd-answer', `
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- 'in:title,body'; then printf '%s' '${answer}'; exit 0; fi
if [ "$1 $2" = "pr list" ]; then echo '[]'; exit 0; fi
exit 1`);
    const g = mainRepo(dir, 'fix(x): [ACME-9001] a (#1)', 'fix(x): [ACME-9002] b (#2)');
    const cache = join(dir, 'cache');
    const r = spawnSync(process.execPath, [CLI, '--classify-only', '--bucket', bucket, '--chief', 'AD', 'ACME-9001', 'ACME-9002'], {
      encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh, CLOUD_ROUTE_GIT_DIR: g, CLOUD_ROUTE_MAIN_REF: 'main', CLOUD_ROUTE_CACHE_DIR: cache, CLOUD_ROUTE_SEARCH_TTL: '600' },
    });
    assert.equal(r.status, 0, r.stderr);
    assert.match(r.stdout, /ACME-9001\tBLOCKED\tmerged-PR search for ACME-9001 failed/);
    assert.match(r.stdout, /ACME-9002\tBLOCKED\tmerged-PR search for ACME-9002 failed/);
    assert.ok(!r.stdout.includes('CLOUD-OK'), r.stdout);
    assert.deepEqual(existsSync(cache) ? readdirSync(cache) : [], [], 'no cache entry is written for an answer that is not a list');
  });
}

test('CLI: a failed per-key search blocks only that key, not the rest of the run', () => {
  const { dir, bucket } = setup();
  const jira = stub(dir, 'jira-two', `
printf '\\x1ebatch\\n'
for k in "\${@:2}"; do
  b="$k\\tTask\\tTo Do\\tt\\n\\nEdit scripts/lanes/example.sh.\\n"
  printf '\\x1e%s %s\\n' "$k" "$(printf "$b" | wc -c)"
  printf "$b"
done`);
  const gh = stub(dir, 'gh-one-bad', `
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- 'ACME-9001 in:title'; then echo boom >&2; exit 1; fi
if [ "$1 $2" = "pr list" ]; then echo '[]'; exit 0; fi
exit 1`);
  const g = mainRepo(dir, 'fix(x): [ACME-9001] a (#1)', 'fix(x): [ACME-9002] b (#2)');
  const r = spawnSync(process.execPath, [CLI, '--classify-only', '--bucket', bucket, '--chief', 'AD', 'ACME-9001', 'ACME-9002'], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh, CLOUD_ROUTE_GIT_DIR: g, CLOUD_ROUTE_MAIN_REF: 'main', CLOUD_ROUTE_CACHE_DIR: join(dir, 'cache') },
  });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /ACME-9001\tBLOCKED\tmerged-PR search for ACME-9001 failed/);
  assert.match(r.stdout, /ACME-9002\tCLOUD-OK/);
});

test('CLI: a merged PR one ticket key search found counts for a later ticket that names its file', () => {
  const { dir, bucket } = setup();
  const jira = stub(dir, 'jira-share', `
printf '\\x1ebatch\\n'
for k in "\${@:2}"; do
  b="$k\\tTask\\tTo Do\\tt\\n\\nEdit scripts/lanes/example.sh.\\n"
  printf '\\x1e%s %s\\n' "$k" "$(printf "$b" | wc -c)"
  printf "$b"
done`);
  const gh = stub(dir, 'gh-share', `
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- 'ACME-9001 in:title'; then
  echo '[{"number":4242,"title":"fix: x (ACME-9001)","body":"","mergedAt":"2099-01-01T00:00:00Z","files":[{"path":"scripts/lanes/example.sh"}]}]'; exit 0
fi
if [ "$1 $2" = "pr list" ]; then echo '[]'; exit 0; fi
exit 1`);
  const g = mainRepo(dir, 'fix(x): [ACME-9001] a (#1)');
  const r = spawnSync(process.execPath, [CLI, '--classify-only', '--bucket', bucket, '--chief', 'AD', 'ACME-9001', 'ACME-9002'], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh, CLOUD_ROUTE_GIT_DIR: g, CLOUD_ROUTE_MAIN_REF: 'main', CLOUD_ROUTE_CACHE_DIR: join(dir, 'cache') },
  });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /ACME-9001\tVERIFY-LOCAL\t.*4242/);
  assert.match(r.stdout, /ACME-9002\tVERIFY-LOCAL\t.*4242/);
});

const twoFiles = (dir) => stub(dir, 'jira-files', `
printf '\\x1ebatch\\n'
for k in "\${@:2}"; do
  f=scripts/lanes/example.sh; [ "$k" = ACME-9002 ] && f=scripts/lanes/other.sh
  b="$k\\tTask\\tTo Do\\tt\\n\\nEdit $f.\\n"
  printf '\\x1e%s %s\\n' "$k" "$(printf "$b" | wc -c)"
  printf "$b"
done`);

test('CLI: a truncated key search blocks its ticket but its PRs still reach a later ticket that names their file', () => {
  const { dir, bucket } = setup();
  const filler = Array.from({ length: 29 }, (_, i) => ({ number: 3000 + i, title: 'x', body: '', mergedAt: '2000-01-01T00:00:00Z', files: [] }));
  const page = JSON.stringify([...filler, { number: 4243, title: 'fix: y', body: '', mergedAt: '2099-01-01T00:00:00Z', files: [{ path: 'scripts/lanes/other.sh' }] }]);
  const gh = stub(dir, 'gh-trunc', `
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- 'ACME-9001 in:title'; then echo '${page}'; exit 0; fi
if [ "$1 $2" = "pr list" ]; then echo '[]'; exit 0; fi
exit 1`);
  const g = mainRepo(dir, 'fix(x): [ACME-9001] a (#1)');
  const r = spawnSync(process.execPath, [CLI, '--classify-only', '--bucket', bucket, '--chief', 'AD', 'ACME-9001', 'ACME-9002'], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: twoFiles(dir), CLOUD_ROUTE_GH_CMD: gh, CLOUD_ROUTE_GIT_DIR: g, CLOUD_ROUTE_MAIN_REF: 'main', CLOUD_ROUTE_CACHE_DIR: join(dir, 'cache') },
  });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /ACME-9001\tBLOCKED\t.*ACME-9001/);
  assert.match(r.stdout, /ACME-9002\tVERIFY-LOCAL\t.*4243/);
});

test('CLI: two searches that return the same PR number keep what each saw, so the later ticket still finds its citation', () => {
  const { dir, bucket } = setup();
  const gh = stub(dir, 'gh-collide', `
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- 'ACME-9001 in:title'; then
  echo '[{"number":4244,"title":"fix: z (ACME-9001)","body":"","mergedAt":"2099-01-01T00:00:00Z","files":[]}]'; exit 0
fi
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- 'ACME-9002 in:title'; then
  echo '[{"number":4244,"title":"fix: z (ACME-9001)","body":"also ACME-9002","mergedAt":"2099-01-02T00:00:00Z","files":[]}]'; exit 0
fi
if [ "$1 $2" = "pr list" ]; then echo '[]'; exit 0; fi
exit 1`);
  const g = mainRepo(dir, 'fix(x): [ACME-9001] a (#1)', 'fix(x): [ACME-9002] b (#2)');
  const r = spawnSync(process.execPath, [CLI, '--classify-only', '--bucket', bucket, '--chief', 'AD', 'ACME-9001', 'ACME-9002'], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: twoFiles(dir), CLOUD_ROUTE_GH_CMD: gh, CLOUD_ROUTE_GIT_DIR: g, CLOUD_ROUTE_MAIN_REF: 'main', CLOUD_ROUTE_CACHE_DIR: join(dir, 'cache') },
  });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /ACME-9001\tVERIFY-LOCAL\t.*4244/);
  assert.match(r.stdout, /ACME-9002\tVERIFY-LOCAL\t.*4244/);
});

test('CLI: a key that is a prefix of another key in the first snapshot of a PR is still found in the second', () => {
  const { dir, bucket } = setup();
  const gh = stub(dir, 'gh-prefix', `
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- 'ACME-90020 in:title'; then
  echo '[{"number":4245,"title":"fix: w","body":"ACME-90020","mergedAt":"2099-01-01T00:00:00Z","files":[]}]'; exit 0
fi
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- 'ACME-9002 in:title'; then
  echo '[{"number":4245,"title":"fix: w","body":"ACME-9002","mergedAt":"2099-01-02T00:00:00Z","files":[]}]'; exit 0
fi
if [ "$1 $2" = "pr list" ]; then echo '[]'; exit 0; fi
exit 1`);
  const g = mainRepo(dir, 'fix(x): [ACME-90020] a (#1)', 'fix(x): [ACME-9002] b (#2)');
  const r = spawnSync(process.execPath, [CLI, '--classify-only', '--bucket', bucket, '--chief', 'AD', 'ACME-90020', 'ACME-9002'], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: twoFiles(dir), CLOUD_ROUTE_GH_CMD: gh, CLOUD_ROUTE_GIT_DIR: g, CLOUD_ROUTE_MAIN_REF: 'main', CLOUD_ROUTE_CACHE_DIR: join(dir, 'cache') },
  });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /ACME-90020\tVERIFY-LOCAL\t.*4245/);
  assert.match(r.stdout, /ACME-9002\tVERIFY-LOCAL\t.*4245/);
});

test('CLI: an empty local answer from a shallow or stale main ref is unknown, so the key is still searched on GitHub', () => {
  const { dir, bucket, jira } = setup();
  const log = join(dir, 'gh.log');
  const gh = stub(dir, 'gh-shallow', `
printf '%s\\n' "$*" >> '${log}'
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- '--state merged'; then echo '[]'; exit 0; fi
if [ "$1 $2" = "pr list" ]; then exit 0; fi
exit 1`);
  const run = (g) => spawnSync(process.execPath, [CLI, '--classify-only', '--bucket', bucket, '--chief', 'AD', 'ACME-9001'], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh, CLOUD_ROUTE_GIT_DIR: g, CLOUD_ROUTE_MAIN_REF: 'main' },
  });
  const searched = () => readFileSync(log, 'utf8').split('\n').filter((l) => l.includes('in:title,body')).length;
  const git = (g, env, ...a) => spawnSync('git', ['-C', g, '-c', 'user.name=t', '-c', 'user.email=t@example.com', '-c', 'commit.gpgsign=false', '-c', 'core.hooksPath=/dev/null', ...a], { encoding: 'utf8', env: { ...process.env, ...env } });
  const src = join(dir, 'src-repo');
  mkdirSync(src, { recursive: true });
  git(src, {}, 'init', '-q', '-b', 'main');
  git(src, {}, 'commit', '-q', '--allow-empty', '-m', 'fix(x): [ACME-9001] an old slice (#1)');
  git(src, {}, 'commit', '-q', '--allow-empty', '-m', 'fix(x): an unrelated change (#2)');
  const shallow = join(dir, 'shallow-repo');
  assert.equal(spawnSync('git', ['clone', '-q', '--depth', '1', `file://${src}`, shallow], { encoding: 'utf8' }).status, 0);
  writeFileSync(log, '');
  assert.equal(run(shallow).status, 0);
  assert.equal(searched(), 1, 'a shallow ref cannot show the key is absent');
  const old = join(dir, 'old-repo');
  mkdirSync(old, { recursive: true });
  git(old, {}, 'init', '-q', '-b', 'main');
  git(old, { GIT_COMMITTER_DATE: '2020-01-01T00:00:00Z', GIT_AUTHOR_DATE: '2020-01-01T00:00:00Z' }, 'commit', '-q', '--allow-empty', '-m', 'fix(x): an unrelated change (#3)');
  writeFileSync(log, '');
  assert.equal(run(old).status, 0);
  assert.equal(searched(), 1, 'a ref last updated before the window cannot show the key is absent');
  const fresh = mainRepo(dir, 'fix(x): an unrelated change (#4)');
  writeFileSync(log, '');
  assert.equal(run(fresh).status, 0);
  assert.equal(searched(), 0, 'a whole, fresh ref that does not name the key still skips the search');
});

test('CLI: a ticket whose files a merged PR touched prints VERIFY-LOCAL with the PR number and writes no brief', () => {
  const { dir, bucket, jira } = setup();
  const gh = stub(dir, 'gh3', `
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- '--state merged'; then
  echo '[{"number":1982,"title":"fix: x","body":"","mergedAt":"2099-01-01T00:00:00Z","files":[{"path":"scripts/lanes/example.sh"}]}]'; exit 0
fi
if [ "$1 $2" = "pr list" ]; then exit 0; fi
exit 1`);
  const r = spawnSync(process.execPath, [CLI, '--bucket', bucket, '--chief', 'AD', 'ACME-9001'], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh },
  });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /ACME-9001\tVERIFY-LOCAL\t.*1982/);
  assert.ok(!existsSync(join(bucket, 'cloud-brief-ACME-9001.md')));
});

test('CLI: a merged-PR list over 1 MiB (the real window list is about 1.6 MiB) still classifies, not BLOCKED as gh failed', () => {
  const { dir, bucket, jira } = setup();
  const gh = stub(dir, 'gh-1mib', `
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- '--state merged'; then
  printf '[{"number":1,"title":"fix: x","body":"'; head -c 1300000 /dev/zero | tr '\\0' x; printf '","mergedAt":"2000-01-01T00:00:00Z","files":[]}]'; exit 0
fi
if [ "$1 $2" = "pr list" ]; then exit 0; fi
exit 1`);
  const r = spawnSync(process.execPath, [CLI, '--classify-only', '--bucket', bucket, '--chief', 'AD', 'ACME-9001'], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh },
  });
  assert.equal(r.status, 0, r.stderr);
  assert.doesNotMatch(r.stderr, /merged PRs unknown/);
  assert.doesNotMatch(r.stdout, /merged-PR list unavailable/);
  assert.match(r.stdout, /ACME-9001\s+CLOUD-OK/);
});

const TREE = ['scripts/hooks/guard-pr-check-literal.sh', 'scripts/hooks/block-destructive-commands.sh', 'scripts/cr/pr-check-context.sh', 'scripts/lanes/example.sh', 'scripts/test-check-ci.sh', 'docs/x.md'];
const T4503 = {
  key: 'ACME-4503', type: 'Task', status: 'To Do', title: 'guard-pr-check-literal: nested shell re-read over-denies eval/bash -c words in argument position',
  description: "guard-pr-check-literal.sh re-reads a nested shell body by word presence.\n- echo eval \"bash scripts/cr/pr-check-context.sh\"\nFix sketch: open a body only when eval/the shell is the segment's command word.",
};
const T4517 = {
  key: 'ACME-4517', type: 'Task', status: 'To Do', title: 'guard-pr-check-literal: carriers not re-read nor named in ponytail (rbash, fish, busybox ash, python3 -c)',
  description: 'guard-pr-check-literal.sh never re-reads these command carriers.\nEach one can carry a guarded scripts/cr gate-script invocation the guard does not see.',
};
const T4653 = {
  key: 'ACME-4653', type: 'Task', status: 'To Do', title: 'Controlled overnight end-to-end eval on a VM: seeded fixture ticket, chief-to-merge scorecard',
  description: 'The fleet scorecard (scripts/lanes/bench/scorecard/) measures production.\nAsk. On a VM snapshot with a scratch repo: seed one or two frozen fixture tickets, arm a chief and let it run unattended.\nEst. 3 worker-days plus heavy bank per run. VM-only (standing rule).',
};

test('a bare hook name in the title resolves to its path and routes HOOK-BYPASS (4503, 4517 shaped)', () => {
  for (const t of [T4503, T4517]) {
    const v = classifyTicket(t, ctx({ tree: TREE }));
    assert.equal(v.class, 'HOOK-BYPASS', t.key);
    assert.ok(v.files.includes('scripts/hooks/guard-pr-check-literal.sh'), t.key);
  }
});

test('a bare hook name shows the overlap when an open PR holds the hook, and stays HOOK-BYPASS', () => {
  const held = [{ file: 'scripts/hooks/guard-pr-check-literal.sh', why: 'open PR 2353' }];
  for (const t of [T4503, T4517]) {
    const v = classifyTicket(t, ctx({ tree: TREE, held }));
    assert.equal(v.class, 'HOOK-BYPASS', t.key);
    assert.match(v.reason, /overlaps .*PR 2353/);
  }
});

test('bare names resolve with or without the extension, never as part of a path or a word', () => {
  const v = (d) => classifyTicket(tk({ title: 't', description: `Edit docs/x.md. ${d}` }), ctx({ tree: TREE }));
  assert.equal(v('See block-destructive-commands.').class, 'HOOK-BYPASS');
  assert.equal(v('See block-destructive-commands.sh.').class, 'HOOK-BYPASS');
  assert.equal(v('See scripts/lanes/block-destructive-commands-notes.md.').files.includes('scripts/hooks/block-destructive-commands.sh'), false);
  assert.equal(v('A well-scoped, read-only change.').class, 'CLOUD-OK');
});

test('VM-only / on a VM / VM snapshot wording is a LOCAL-NATIVE run-time need (4653 shaped)', () => {
  const v = classifyTicket(T4653, ctx({ tree: TREE }));
  assert.equal(v.class, 'LOCAL-NATIVE');
  assert.match(v.reason, /run-time need/);
  for (const need of ['This is VM-only.', 'Run it on a VM first.', 'Take a VM snapshot before.', 'It runs inside the test VM.']) {
    assert.equal(classifyTicket(tk({ description: `Edit scripts/lanes/example.sh. ${need}` }), ctx({ tree: TREE })).class, 'LOCAL-NATIVE', need);
  }
});

test('a named file the router cannot resolve never gets CLOUD-OK', () => {
  const v = classifyTicket(tk({ description: 'Edit scripts/gone-dir/missing.sh.' }), ctx({ tree: TREE }));
  assert.equal(v.class, 'LOCAL-NATIVE');
  assert.match(v.reason, /scripts\/gone-dir\/missing\.sh/);
  assert.equal(classifyTicket(tk({ description: 'Edit scripts/lanes/new-file.sh.' }), ctx({ tree: TREE })).class, 'CLOUD-OK');
  assert.equal(classifyTicket(tk({ description: 'Edit docs/x.md.' }), ctx({ tree: TREE })).class, 'CLOUD-OK');
});

test('an unavailable file tree is BLOCKED, never CLOUD-OK', () => {
  const v = classifyTicket(tk(), ctx({ treeUnknown: true }));
  assert.equal(v.class, 'BLOCKED');
  assert.match(v.reason, /file tree unavailable/);
});

const MATRIX = JSON.parse(readFileSync(join(HERE, '..', 'cloud-capabilities.json'), 'utf8'));

test('matrix: every row is does / cannot / partial and cites a cloud observation', () => {
  assert.ok(MATRIX.rows.length > 0);
  for (const r of MATRIX.rows) {
    assert.match(r.id, /^[a-z0-9-]+$/, JSON.stringify(r));
    assert.ok(['does', 'cannot', 'partial'].includes(r.state), r.id);
    assert.ok(r.evidence && r.evidence.length > 0, `${r.id} has no evidence`);
    if (r.state !== 'does') assert.ok(r.local_split, `${r.id} has no local split`);
    if (r.match) new RegExp(r.match, 'i');
  }
});

test('matrix: a run-time need names the matrix row it matched', () => {
  const v = classifyTicket(tk({ description: 'Edit scripts/a.sh. It reads the luna vault.' }), ctx());
  assert.equal(v.class, 'LOCAL-NATIVE');
  assert.match(v.reason, /\[cloud-matrix: luna-vault\]/);
});

test('matrix: cloud-route routes from the matrix it is given, not from code', () => {
  const matrix = { rows: [{ id: 'frob', state: 'cannot', evidence: 'x', local_split: 'local', match: '\\bfrobnicate\\b', route: 'LOCAL-NATIVE' }], max_asks: 1 };
  const frob = classifyTicket(tk({ description: 'Edit scripts/a.sh. It runs frobnicate.' }), ctx({ matrix }));
  assert.equal(frob.class, 'LOCAL-NATIVE');
  assert.match(frob.reason, /\[cloud-matrix: frob\]/);
  assert.equal(classifyTicket(tk({ description: 'Edit scripts/a.sh. It reads the luna vault.' }), ctx({ matrix })).class, 'CLOUD-OK');
  const two = classifyTicket(tk({ description: 'Asks:\n1. one in scripts/a.sh\n2. two' }), ctx({ matrix }));
  assert.equal(two.class, 'LOCAL-NATIVE');
  assert.match(two.reason, /2 asks \(more than 1\)/);
});

test('matrix: a matrix with no match rows has no run-time need', () => {
  const matrix = { rows: [{ id: 'note', state: 'does', evidence: 'x' }], max_asks: 3 };
  assert.equal(classifyTicket(tk({ description: 'Edit scripts/a.sh. It reads the luna vault.' }), ctx({ matrix })).class, 'CLOUD-OK');
});

test('a ticket naming a directory with a held file under it is an overlap, naming the file and its holder', () => {
  const dirTicket = tk({ description: 'Tidy the helpers under scripts/lanes/.' });
  const v = classifyTicket(dirTicket, ctx({ held: [{ file: 'scripts/lanes/other.sh', why: 'open PR 77' }] }));
  assert.notEqual(v.class, 'BLOCKED');
  assert.match(v.reason, /overlaps scripts\/lanes\/ \(contains held scripts\/lanes\/other\.sh, open PR 77\)/);
  const exact = classifyTicket(tk({ description: 'Tidy scripts/lanes/ and fix scripts/lanes/other.sh.' }), ctx({ held: [{ file: 'scripts/lanes/other.sh', why: 'open PR 77' }] }));
  assert.notEqual(exact.class, 'BLOCKED');
  assert.match(exact.reason, /overlaps .*scripts\/lanes\/other\.sh \(open PR 77\)/);
  assert.match(classifyTicket(dirTicket, ctx({ held: [{ file: 'scripts/lanes/', why: 'live worker' }] })).reason, /overlaps scripts\/lanes\/ \(live worker\)/);
  const clear = classifyTicket(dirTicket, ctx({ held: [{ file: 'scripts/other/x.sh', why: 'open PR 78' }] }));
  assert.equal(clear.class, 'CLOUD-OK');
  assert.doesNotMatch(clear.reason, /overlaps/);
});

test('a hook or trust-path ticket naming a directory with a held file under it keeps its class and shows the overlap', () => {
  const held = [{ file: 'scripts/lanes/other.sh', why: 'open PR 77' }];
  const want = { 'Fix scripts/hooks/guard.sh and tidy scripts/lanes/.': 'HOOK-BYPASS', 'Fix scripts/ci/check.sh and tidy scripts/lanes/.': 'LOCAL-NATIVE' };
  for (const [d, cls] of Object.entries(want)) {
    const v = classifyTicket(tk({ description: d }), ctx({ held }));
    assert.equal(v.class, cls, d);
    assert.match(v.reason, /overlaps scripts\/lanes\/ \(contains held scripts\/lanes\/other\.sh, open PR 77\)/);
  }
});

test('a directory named with trailing punctuation and no slash still overlaps a held file under it', () => {
  const held = [{ file: 'scripts/lanes/other.sh', why: 'open PR 77' }];
  const v = classifyTicket(tk({ description: 'Tidy the helpers in scripts/lanes.' }), ctx({ held, tree: [...TREE, 'scripts/lanes/other.sh'] }));
  assert.notEqual(v.class, 'BLOCKED');
  assert.ok(v.files.includes('scripts/lanes/'));
  assert.match(v.reason, /overlaps scripts\/lanes\/ \(contains held scripts\/lanes\/other\.sh/);
});

test('a directory that only an open PR creates still overlaps, with or without the file tree', () => {
  const held = [{ file: 'scripts/lanes/newdir/a.sh', why: 'open PR 77' }];
  for (const c of [ctx({ held, tree: TREE }), ctx({ held })]) {
    for (const d of ['Tidy the helpers in scripts/lanes/newdir.', 'Fix scripts/hooks/guard.sh and tidy scripts/lanes/newdir.', 'Fix scripts/ci/check.sh and tidy scripts/lanes/newdir.']) {
      const v = classifyTicket(tk({ description: d }), c);
      assert.notEqual(v.class, 'BLOCKED', d);
      assert.match(v.reason, /overlaps scripts\/lanes\/newdir\/? \(contains held scripts\/lanes\/newdir\/a\.sh, open PR 77\)/, d);
    }
  }
});

test('CLI: a key search is cached per key for CLOUD_ROUTE_SEARCH_TTL seconds; TTL 0 and an expired entry search again', () => {
  const { dir, bucket, jira } = setup();
  const log = join(dir, 'gh-cache.log');
  const gh = stub(dir, 'gh-cache', `
printf '%s\\n' "$*" >> '${log}'
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- '--state merged'; then echo '[]'; exit 0; fi
if [ "$1 $2" = "pr list" ]; then exit 0; fi
exit 1`);
  const g = mainRepo(dir, 'fix(x): [ACME-9001] an earlier slice (#1)');
  const cache = join(dir, 'search-cache');
  const run = (ttl) => spawnSync(process.execPath, [CLI, '--classify-only', '--bucket', bucket, '--chief', 'AD', 'ACME-9001'], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh, CLOUD_ROUTE_GIT_DIR: g, CLOUD_ROUTE_MAIN_REF: 'main', CLOUD_ROUTE_CACHE_DIR: cache, CLOUD_ROUTE_SEARCH_TTL: ttl },
  });
  const searched = () => readFileSync(log, 'utf8').split('\n').filter((l) => l.includes('in:title,body')).length;
  const windowReads = () => readFileSync(log, 'utf8').split('\n').filter((l) => l.includes('merged:>=')).length;
  assert.equal(run('600').status, 0);
  assert.equal(searched(), 1, 'the first run searches');
  assert.equal(run('600').status, 0);
  assert.equal(searched(), 1, 'the second run inside the TTL reads the cached search');
  assert.equal(windowReads(), 2, 'the merged-window list is read fresh on every run');
  assert.equal(run('0').status, 0);
  assert.equal(searched(), 2, 'TTL 0 searches again');
  assert.equal(run('600').status, 0);
  assert.equal(searched(), 2, 'the entry written by the first run is still inside the TTL');
  const f = join(cache, readdirSync(cache)[0]);
  const entry = JSON.parse(readFileSync(f, 'utf8'));
  writeFileSync(f, JSON.stringify({ ...entry, at: entry.at - 7200e3 }));
  assert.equal(run('600').status, 0);
  assert.equal(searched(), 3, 'an entry older than the TTL is searched again');
});

test('CLI: a key that is not a plain key is searched live but never cached, and writes nothing outside the cache folder; a plain key is still cached', () => {
  const { dir, bucket } = setup();
  const odd = 'x/../../escape';
  const jira = stub(dir, 'jira-any', `printf '%s\\tTask\\tTo Do\\tt\\n\\nEdit scripts/lanes/example.sh.\\n' "$2"`);
  const log = join(dir, 'gh-odd.log');
  const gh = stub(dir, 'gh-odd', `
printf '%s\\n' "$*" >> '${log}'
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- '--state merged'; then echo '[]'; exit 0; fi
if [ "$1 $2" = "pr list" ]; then exit 0; fi
exit 1`);
  const g = mainRepo(dir, `fix(x): [${odd}] odd (#1)`, 'fix(x): [ACME-123] plain (#2)');
  const cache = join(dir, 'search-cache');
  const run = (key) => spawnSync(process.execPath, [CLI, '--classify-only', '--bucket', bucket, '--chief', 'AD', key], {
    encoding: 'utf8', env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh, CLOUD_ROUTE_GIT_DIR: g, CLOUD_ROUTE_MAIN_REF: 'main', CLOUD_ROUTE_CACHE_DIR: cache, CLOUD_ROUTE_SEARCH_TTL: '600' },
  });
  const searched = () => readFileSync(log, 'utf8').split('\n').filter((l) => l.includes('in:title,body')).length;
  assert.equal(run(odd).status, 0);
  assert.equal(searched(), 1, 'the odd key is still searched live');
  assert.equal(existsSync(join(dir, 'escape.json')), false, 'nothing lands outside the cache folder');
  assert.equal(existsSync(cache) ? readdirSync(cache).length : 0, 0, 'the odd key is not cached at all');
  assert.equal(run(odd).status, 0);
  assert.equal(searched(), 2, 'the odd key is searched again, never read from a cache');
  assert.equal(run('ACME-123').status, 0);
  assert.equal(searched(), 3);
  assert.equal(run('ACME-123').status, 0);
  assert.equal(searched(), 3, 'a plain key is still cached and read back');
  assert.equal(readdirSync(cache).length, 1);
});

test('CLI: with no CLOUD_ROUTE_GH_CMD the merged-PR reads go through gh-read.sh (the read token)', () => {
  const { dir, bucket, jira } = setup();
  const bin = join(dir, 'ghbin');
  mkdirSync(bin);
  stub(bin, 'gh', `
if [ "$1 $2" = "pr list" ] && printf '%s ' "$@" | grep -q -- '--state merged'; then echo '[]'; exit 0; fi
if [ "$1 $2" = "pr list" ]; then exit 0; fi
exit 1`);
  const empty = join(dir, 'no-env');
  mkdirSync(empty);
  const env = { ...process.env, PATH: `${bin}:${process.env.PATH}`, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_SEARCH_TTL: '0', GH_READ_ENV_ROOT: empty };
  delete env.CLOUD_ROUTE_GH_CMD;
  delete env.GH_READ_QUIET;
  delete env.GH_TOKEN;
  const g = mainRepo(dir, 'fix(x): an unrelated change (#1)');
  const r = spawnSync(process.execPath, [CLI, '--classify-only', '--bucket', bucket, '--chief', 'AD', 'ACME-9001'], {
    encoding: 'utf8', env: { ...env, CLOUD_ROUTE_GIT_DIR: g, CLOUD_ROUTE_MAIN_REF: 'main' },
  });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stderr, /gh-read: read token missing or unreadable/, 'the read helper ran: it names the missing read token');
});

import * as route from '../cloud-route.mjs';

const JIRA_STUB = `#!/usr/bin/env node
const fs = require('node:fs');
const [, , op, ...keys] = process.argv;
const dir = process.env.JIRA_STUB_DIR;
fs.appendFileSync(dir + '/count', [op, ...keys].join(' ') + '\\n');
const mode = process.env.JIRA_STUB_MODE || 'batch';
const block = (k) => { try { return fs.readFileSync(dir + '/fix/' + k + '.txt'); } catch { return null; } };
const fail = (k) => { process.stderr.write('jira: get ' + k + ' failed: 404\\n'); process.exitCode = 1; };
if (keys.length === 1) {
  const b = block(keys[0]);
  if (b === null) fail(keys[0]); else process.stdout.write(b);
} else if (mode === 'old') {
  process.stderr.write("error: too many arguments for 'get'. Expected 1 argument but got " + keys.length + ".\\n");
  process.exitCode = 1;
} else if (mode === 'empty') {
} else if (mode === 'kill') {
  const b = block(keys[0]) ?? Buffer.alloc(0);
  fs.writeSync(1, Buffer.concat([Buffer.from('\\x1Ebatch\\n\\x1E' + keys[0] + ' ' + b.length + '\\n'), b.subarray(0, Math.floor(b.length / 2))]));
  process.kill(process.pid, 'SIGKILL');
} else {
  process.stdout.write('\\x1Ebatch\\n');
  for (const k of keys) {
    const b = block(k);
    if (b === null) { fail(k); break; }
    process.stdout.write(Buffer.concat([Buffer.from('\\x1E' + k + ' ' + b.length + '\\n'), b]));
  }
}
`;

const tkt = (key, { status = 'To Do', title = 'a ticket', body = '' } = {}) => `${key}\tTask\t${status}\t${title}\n\n${body}\n`;

function classifyRun(keys, fixtures, mode, extra = {}) {
  const { dir, bucket, gh } = setup();
  const sd = join(dir, 'stubdir');
  mkdirSync(join(sd, 'fix'), { recursive: true });
  writeFileSync(join(sd, 'count'), '');
  for (const [k, v] of Object.entries(fixtures)) if (v !== null) writeFileSync(join(sd, 'fix', `${k}.txt`), v);
  const jira = stub(dir, 'jira-stub', '');
  writeFileSync(jira, JIRA_STUB);
  const r = spawnSync(process.execPath, [CLI, '--classify-only', '--bucket', bucket, '--chief', 'AD', ...keys], {
    encoding: 'utf8', maxBuffer: 64 * 1024 * 1024,
    env: { ...process.env, CLOUD_ROUTE_JIRA_CMD: jira, CLOUD_ROUTE_GH_CMD: gh, CLOUD_ROUTE_CACHE_DIR: join(dir, 'cache'), JIRA_STUB_DIR: sd, JIRA_STUB_MODE: mode, ...extra },
  });
  const starts = readFileSync(join(sd, 'count'), 'utf8').split('\n').filter(Boolean);
  return { status: r.status, stdout: r.stdout, stderr: r.stderr, starts };
}

function bothWays(keys, fixtures, batchMode = 'batch') {
  const perKey = classifyRun(keys, fixtures, 'old');
  const batch = classifyRun(keys, fixtures, batchMode);
  assert.equal(batch.stdout, perKey.stdout, `stdout differs\n--- batch\n${batch.stdout}\n--- per key\n${perKey.stdout}`);
  assert.equal(batch.status, perKey.status);
  return { perKey, batch };
}

const GOLDEN_KEYS = Array.from({ length: 8 }, (_, i) => `ACME-910${i + 1}`);
const goldenFixtures = (pad = '') => Object.fromEntries([
  { title: `small fix${pad}`, body: `Edit scripts/lanes/example.sh.${pad}` },
  { title: 'same file again', body: 'Edit scripts/lanes/example.sh.' },
  { title: `big one${pad}`, body: `Asks:\n1. a scripts/b.sh\n2. b\n3. c\n4. d\n${pad}` },
  { title: 'guard', body: 'Edit scripts/hooks/x.sh.' },
  { status: 'Done', title: 'closed', body: 'Edit scripts/lanes/other.sh.' },
  { title: 'trust', body: `Edit scripts/ci/thing.sh.${pad}` },
  { title: 'another small fix', body: 'Edit scripts/lanes/second.sh.' },
  { title: 'vault', body: 'Read the luna vault and edit scripts/lanes/third.sh.' },
].map((o, i) => [GOLDEN_KEYS[i], tkt(GOLDEN_KEYS[i], o)]));

test('classify: 20 keys start the Jira CLI once', () => {
  const keys = Array.from({ length: 20 }, (_, i) => `ACME-92${String(i).padStart(2, '0')}`);
  const fx = Object.fromEntries(keys.map((k, i) => [k, tkt(k, { body: `Edit scripts/lanes/file${i}.sh.` })]));
  const r = classifyRun(keys, fx, 'batch');
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout.split('\n').filter(Boolean).length, 20);
  assert.equal(r.starts.length, 1, r.starts.join('\n'));
  assert.equal(r.starts[0].split(' ').length, 21, 'one start, all 20 keys on it');
});

test('classify golden: 8 keys over every class print the same on the per-key and the batch path', () => {
  const { perKey, batch } = bothWays(GOLDEN_KEYS, goldenFixtures());
  const classes = new Set(batch.stdout.split('\n').filter(Boolean).map((l) => l.split('\t')[1]));
  for (const c of ['CLOUD-OK', 'LOCAL-NATIVE', 'HOOK-BYPASS', 'BLOCKED']) assert.ok(classes.has(c), `${c} in ${[...classes]}`);
  assert.match(batch.stdout, /overlaps scripts\/lanes\/example\.sh \(routed ACME-9101 this run\)/);
  assert.equal(perKey.starts.length, 9, 'the old build costs the batch try plus one start per key');
  assert.equal(batch.starts.length, 1);
});

test('classify golden with multi-byte text: same output, one start, so the batch was used and not the fallback', () => {
  const { batch } = bothWays(GOLDEN_KEYS, goldenFixtures(' — → 日本'));
  assert.equal(batch.starts.length, 1);
});

test('classify edge: a key failing mid-run prints the keys before it, ends at it, and is never read twice', () => {
  const fx = goldenFixtures();
  fx['ACME-9104'] = null;
  const { perKey, batch } = bothWays(GOLDEN_KEYS, fx);
  assert.equal(batch.status, 1);
  assert.equal(batch.stdout.split('\n').filter(Boolean).length, 3);
  assert.equal(batch.starts.length, 1, batch.starts.join('\n'));
  assert.ok(!batch.starts.some((l) => l === 'get ACME-9104'));
  assert.ok(perKey.starts.length > 1);
});

test('classify edge: the first key failing prints nothing, exits 1, one start', () => {
  const fx = goldenFixtures();
  fx['ACME-9101'] = null;
  const { batch } = bothWays(GOLDEN_KEYS, fx);
  assert.equal(batch.status, 1);
  assert.equal(batch.stdout, '');
  assert.equal(batch.starts.length, 1);
});

test('classify edge: an old build (exit 1, empty stdout) takes the per-key path', () => {
  const r = classifyRun(GOLDEN_KEYS, goldenFixtures(), 'old');
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.starts.length, 9);
  assert.equal(r.starts[0].split(' ').length, 9);
});

test('classify edge: empty stdout with exit 0 takes the per-key path', () => {
  const { batch } = bothWays(GOLDEN_KEYS, goldenFixtures(), 'empty');
  assert.equal(batch.starts.length, 9);
});

test('classify edge: a block holding a separator-shaped line cannot start a frame', () => {
  const fx = goldenFixtures();
  fx['ACME-9101'] = tkt('ACME-9101', { title: 'small fix', body: 'Edit scripts/lanes/example.sh.\n\x1EACME-9102 5\nmore' });
  const { batch } = bothWays(GOLDEN_KEYS, fx);
  assert.equal(batch.starts.length, 1);
});

test('classify edge: a run of one key is one start with no batch', () => {
  const { batch } = bothWays(['ACME-9101'], goldenFixtures());
  assert.deepEqual(batch.starts, ['get ACME-9101']);
});

test('classify edge: a killed batch (signal, half a frame on stdout) falls back to the per-key path before any verdict', () => {
  const { batch } = bothWays(GOLDEN_KEYS, goldenFixtures(), 'kill');
  assert.equal(batch.starts.length, 9);
});

test('classify: a 3 MB batch classifies through the batch path with one start', () => {
  const fx = goldenFixtures();
  fx['ACME-9103'] = tkt('ACME-9103', { title: 'large', body: `Edit scripts/lanes/example.sh.\n${'lorem ipsum dolor sit amet\n'.repeat(Math.ceil((3 * 1024 * 1024) / 27))}` });
  assert.ok(fx['ACME-9103'].length > 3 * 1024 * 1024);
  const batch = classifyRun(GOLDEN_KEYS, fx, 'batch');
  assert.equal(batch.status, 0, batch.stderr);
  assert.equal(batch.stdout.split('\n').filter(Boolean).length, 8);
  assert.match(batch.stdout, /^ACME-9103\tCLOUD-OK\t/m);
  assert.equal(batch.starts.length, 1);
});

test('parseBatch: frames are taken by byte length; a wrong shape is not ok', () => {
  assert.equal(typeof route.parseBatch, 'function');
  const frame = (k, s) => { const b = Buffer.from(s); return Buffer.concat([Buffer.from(`\x1E${k} ${b.length}\n`), b]); };
  const marker = Buffer.from('\x1Ebatch\n');
  const good = Buffer.concat([marker, frame('A-1', 'café 日本\n'), frame('B-2', '\x1EA-1 99\nx\n')]);
  const r = route.parseBatch(good, ['A-1', 'B-2']);
  assert.equal(r.ok, true);
  assert.equal(r.blocks.get('A-1'), 'café 日本\n');
  assert.equal(r.blocks.get('B-2'), '\x1EA-1 99\nx\n');
  const bad = {
    'out-of-order key': Buffer.concat([marker, frame('B-2', 'x\n'), frame('A-1', 'y\n')]),
    'repeated key': Buffer.concat([marker, frame('A-1', 'x\n'), frame('A-1', 'y\n')]),
    'length past the end': Buffer.concat([marker, Buffer.from('\x1EA-1 500\nshort\n')]),
    'trailing bytes': Buffer.concat([marker, frame('A-1', 'x\n'), frame('B-2', 'y\n'), Buffer.from('junk')]),
    'no marker': Buffer.concat([frame('A-1', 'x\n'), frame('B-2', 'y\n')]),
    'empty': Buffer.alloc(0),
  };
  for (const [name, buf] of Object.entries(bad)) assert.equal(route.parseBatch(buf, ['A-1', 'B-2']).ok, false, name);
});
