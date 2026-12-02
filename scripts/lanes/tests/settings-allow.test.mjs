// scripts/lanes/tests/settings-allow.test.mjs
// The project permissions.allow list must not auto-approve a
// trust-root script (scripts/cr/, scripts/guardrails/, scripts/hooks/) by
// prefix. A prefix or glob rule approves every spelling the shell accepts —
// `//`, `./`, brace lists, `..` traversal out of an allowed directory, a
// quiet-run wrapper around a second command — without the classifier or the
// operator ever seeing it. Only per-script literal rules are safe, plus the
// two exact /pr-check step-0 literals and quiet-run's enumerated `suite` rules
// (quiet-run.sh refuses a `..` argv component itself).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { execFileSync, spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { env as hostEnv } from 'node:process';
import { BASH_BIN } from './lib/resolve-bash.mjs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { resolveProfile } from '../plugin-profiles.mjs';

const REPO_ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
const SETTINGS = JSON.parse(readFileSync(join(REPO_ROOT, '.claude', 'settings.json'), 'utf8'));
const REG = JSON.parse(readFileSync(join(REPO_ROOT, 'scripts', 'lanes', 'plugin-profiles.json'), 'utf8'));
const ALLOW = SETTINGS.permissions.allow.filter((r) => r.startsWith('Bash('));
// What a worker-profile session sees: the project list plus the profile's gateAllow.
const WORKER_SESSION_ALLOW = [...ALLOW, ...REG.gateAllow];

const STEP0 = [
  'bash scripts/cr/pr-check-context.sh',
  'bash scripts/cr/pr-check-env.sh CR_CLAUDE_AGENTS',
];

// Exact (no wildcard-tail) per-script literals beyond STEP0 —
// each is a genuinely fixed invocation (no worker-supplied variable argument),
// so the LITERAL_FILE wildcard-tail shape below does not apply to them.
// scripts/cr/cr-scores.sh is deliberately NOT here — its
// gateAllow grant is a `:*`-tail rule (args vary by call site), modeled the
// same as the pre-existing ledger-append.sh/clear-review-marker.sh `:*` grants,
// so it is excluded from the RIDERS check below for the same reason (see
// that check's comment) rather than asserted exact.
const EXACT_LITERALS = [
  'bash scripts/cr/doc-freshness-advisory.sh',
  'bash scripts/cr/known-findings.sh --diff',
];

// The PROJECT and worker-profile relative merge-on-green rules
// were retired — only the anchored spelling (ANCHOR_LITERALS below) is
// pre-approved by those registries now. A user-scope settings rule (outside
// this repo, per-station) may still admit the relative spelling; this test
// asserts against the project/profile registries only.
const RETIRED_LITERALS = [
  'bash scripts/handover/merge-on-green.sh',
  'bash scripts/handover/merge-on-green.sh --jira-transition',
];

// The merge-gate ENTRY runs from the $HIMMEL_REPO anchor, not
// branch-controlled bytes. This is a `:*`-tail rule (unlike the two exact
// literals above), so it covers both the bare and --jira-transition spellings.
const ANCHOR_LITERALS = [
  'bash "$HIMMEL_REPO/scripts/handover/merge-on-green.sh"',
  'bash "$HIMMEL_REPO/scripts/handover/merge-on-green.sh" --jira-transition',
];

// A model of the documented rule forms, not the harness matcher: `X:*` = X or
// X plus a space-separated tail; a body with `*` is a glob whose `*` matches
// any characters (slashes and spaces included), and a trailing ` *` also
// matches the bare prefix; anything else is exact. It can UNDER-match the
// real harness — a command that differs only by a run of extra whitespace
// (a double space the harness may still treat as a separator), or one that
// reaches a guarded literal through an indirection the harness's own matcher
// may still resolve (e.g. `xargs bash scripts/cr/x.sh`), can read here as "no
// rule matches" even though the real matcher would catch it. That is the
// UNSAFE direction for a "matches nothing" RED assertion: a false negative
// hides a gap instead of manufacturing one. Treat a RED row that passes here
// as a lower bound on what the harness refuses, not proof of it.
function ruleMatches(rule, command) {
  const body = /^Bash\(([\s\S]*)\)$/.exec(rule)?.[1];
  if (body === undefined) return false;
  if (body.endsWith(':*')) {
    const prefix = body.slice(0, -2);
    return command === prefix || command.startsWith(`${prefix} `);
  }
  if (!body.includes('*')) return command === body;
  const esc = (s) => s.replace(/[.+?^${}()|[\]\\]/g, '\\$&');
  const glob = new RegExp(`^${body.split('*').map(esc).join('[\\s\\S]*')}$`);
  return glob.test(command) || (body.endsWith(' *') && command === body.slice(0, -2));
}
const matching = (rules, command) => rules.filter((r) => ruleMatches(r, command));

test('the matcher model itself: prefix, glob and exact forms', () => {
  assert.ok(ruleMatches('Bash(bash scripts/*)', 'bash scripts/lanes/../cr/x.sh'));
  assert.ok(ruleMatches('Bash(ls *)', 'ls'));
  assert.ok(ruleMatches('Bash(bash scripts/a.sh:*)', 'bash scripts/a.sh --x'));
  assert.ok(!ruleMatches('Bash(bash scripts/a.sh:*)', 'bash scripts/a.sh/../cr/x.sh'));
  assert.ok(!ruleMatches('Bash(bash scripts/a.sh)', 'bash scripts/a.sh --x'));
});

// RED rows: every one of these reaches a trust-root script (or runs an
// arbitrary second command) and must match NO rule a session auto-allows.
const TRUST_SPELLINGS = [
  // scripts/cr/impacted-suites.sh:*, orphan-check.sh:* and
  // review-round.sh:* are granted via plugin-profiles.json's gateAllow (safety rationale
  // in the PR body), never in .claude/settings.json itself (TRUST_DIR forbids
  // a wildcard-tail trust-root rule there) — so a bare/space-tailed
  // invocation of any of the three is sanctioned for a WORKER session only, see
  // WORKER_SESSION_SANCTIONED below. These two prove the wildcard tail cannot be ridden
  // past the granted script's own filename into a trust-root escape.
  'bash scripts/cr/impacted-suites.sh/../clear-review-marker.sh',
  'bash scripts/cr/review-round.sh/../clear-review-marker.sh',
  'bash scripts//cr/clear-review-marker.sh',
  'bash ./scripts/cr/clear-review-marker.sh',
  'bash scripts/{cr,x}/clear-review-marker.sh',
  'bash scripts/c?/clear-review-marker.sh',
  'CR_X=1 bash scripts/cr/clear-review-marker.sh',
  'bash scripts/lanes/../cr/clear-review-marker.sh',
  'bash scripts/check-ci.sh/../cr/clear-review-marker.sh',
  'bash scripts/handover/test-x/../../cr/clear-review-marker.sh',
  'bash scripts/hooks/test-x/../../evil.sh',
  'bash scripts/hooks/guard-pr-check-literal.sh',
  'bash scripts/guardrails/leak-classes.sh',
  'bash scripts/quiet-run.sh x -- bash scripts/cr/y.sh',
  'bash scripts/quiet-run.sh suite -- bash scripts/cr/y.sh',
  'bash scripts/cr/pr-check-context.sh --x',
  'bash scripts/cr/pr-check-env.sh CR_PROFILE',
  'bash tests/../scripts/cr/clear-review-marker.sh',
  'bash marketplace/plugins/../../scripts/cr/clear-review-marker.sh',
];

for (const command of TRUST_SPELLINGS) {
  test(`no project allow rule matches: ${command}`, () => {
    assert.deepEqual(matching(ALLOW, command), []);
  });
}

// The gateAllow scripts/cr/ writers are literal `:*` rules, so only a
// spelling that is not their literal prefix must stay unmatched for a worker.
for (const command of TRUST_SPELLINGS.filter((c) => !/^bash scripts\/cr\/(clear-cr-marker|write-verdicts|ledger-append|panel-first-pass|docs-audit-panel)\.sh( |$)/.test(c))) {
  test(`no worker-profile allow rule matches: ${command}`, () => {
    assert.deepEqual(matching(WORKER_SESSION_ALLOW, command), []);
  });
}

// An exact scripts/cr literal with a second command riding
// behind it must match no rule either - the literal grants that one command,
// never a compound. (The `:*` gateAllow rules, including ledger-append.sh,
// clear-review-marker.sh and cr-scores.sh, are left out: this text
// model lets a `:*` tail absorb anything after a space, including a
// `; rider`, while the harness matches each subcommand. All three scripts
// are TARGETS of guard-pr-check-literal.sh, which
// denies any command naming them that is not one simple command - no
// `;`/`&`/`|`/backtick/`()`/redirect/embedded newline - BEFORE gateAllow is
// ever consulted, IN A HIMMEL-PROJECT SESSION (the hook is registered only
// in this repo's own hook chain, not at user scope - a worker launched against
// a non-himmel target repo does not load it) - so
// within a himmel-project session a rider can never actually reach these
// scripts' wildcard tail. This is a MODEL claim, not proof:
// gate-allow-hook-survival.test.mjs spawns the real hook binary with real
// rider payloads and asserts its actual exit code. The full audit is in
// plugin-profiles.json's _comment_gateAllow,
// including the gate-evidence-forgery caveat this rider-only
// check does not cover.)
const RIDERS = ['; evil', ' && evil', ' || evil', ' | sh', ' $(evil)', ' `evil`', '\nevil', ' & evil'];
for (const literal of [...STEP0, ...EXACT_LITERALS].filter((c) => c.startsWith('bash scripts/cr/'))) {
  for (const rider of RIDERS) {
    const command = `${literal}${rider}`;
    test(`no allow rule matches a literal with a rider: ${JSON.stringify(command)}`, () => {
      assert.deepEqual(matching(WORKER_SESSION_ALLOW, command), []);
    });
  }
}

// Controls: the sanctioned literals and the common non-trust families a worker
// and a chief run every session still auto-allow.
const SANCTIONED = [
  ...STEP0,
  ...EXACT_LITERALS,
  ...ANCHOR_LITERALS,
  'bash scripts/check-ci.sh 1090',
  'bash scripts/context-fill.sh',
  'bash scripts/handover/queue-lock.sh acquire /abs/doc.md',
  'bash scripts/handover/wrap-subtree-check.sh',
  'bash scripts/handover/chief-kit/go.sh 1090 abc',
  'bash scripts/lanes/worker-burn.sh HIMMEL-1-N1-x',
  'bash scripts/lanes/worker-pr-open.sh /t/title /t/body',
  'bash scripts/lib/usage-preflight.sh',
  'bash scripts/git/restore-to-head.sh scripts/x.sh',
  'git push',
  'bash scripts/quiet-run.sh suite -- bash scripts/cr/test-clear-cr-marker.sh',
  'SUITE_LOCK_WAIT=60 bash scripts/quiet-run.sh suite -- bash scripts/hooks/test-guard-pr-check-literal.sh',
];

for (const command of SANCTIONED) {
  test(`a project allow rule still matches: ${command}`, () => {
    assert.ok(matching(ALLOW, command).length > 0, `no rule matches ${command}`);
  });
}

for (const command of RETIRED_LITERALS) {
  test(`the retired relative merge-on-green rule matches no rule: ${command}`, () => {
    assert.deepEqual(matching(WORKER_SESSION_ALLOW, command), []);
  });
}

// These six are wildcard-tail trust-root grants that live ONLY in
// plugin-profiles.json's gateAllow (TRUST_DIR forbids them in the project
// .claude/settings.json), so a worker sees them via WORKER_SESSION_ALLOW but a bare
// chief/user session does not.
const WORKER_SESSION_SANCTIONED = [
  'bash scripts/cr/docs-audit-panel.sh --head abc1234 --branch fix/x',
  'bash scripts/cr/panel-first-pass.sh --head abc1234 --branch fix/x',
  'bash scripts/cr/write-verdicts.sh prior-blocking --branch fix/x',
  // Granted via gateAllow: impacted-suites.sh full-file read,
  // orphan-check.sh read-only basis, review-round.sh full-file read (safety
  // rationale in the PR body).
  'bash scripts/cr/impacted-suites.sh abc1234..def5678',
  'bash scripts/cr/orphan-check.sh --head abc1234',
  'bash scripts/cr/review-round.sh start --branch fix/x',
];

for (const command of WORKER_SESSION_SANCTIONED) {
  test(`a worker-profile allow rule matches: ${command}`, () => {
    assert.ok(matching(WORKER_SESSION_ALLOW, command).length > 0, `no worker rule matches ${command}`);
  });
}

// Structural: enumerate every rule that names a repo path and fail on any
// shape that can reach a trust root by prefix.
const TRUST_DIR = /(^|\s)(\S*\/)?scripts\/(cr|guardrails|hooks)\//;
const QUIET_SUITE = /^(SUITE_LOCK_WAIT=60 )?bash scripts\/quiet-run\.sh suite -- bash (scripts|templates\/luna-second-brain\/scripts)(\/[a-z-]+)*\/test-\*\.sh$/;
const LITERAL_FILE = /^(bash|bun|nohup bun) [A-Za-z0-9_./-]+\.(sh|ts|mjs|js):\*$/;
const QMD_BOUNDED = /^bash scripts\/lib\/qmd-bounded\.sh (query|search|vsearch|get|multi-get|ls|status):\*$/;

// The pre-existing PROJECT-level rule in .claude/settings.json,
// `Bash(bash scripts/cr/cr-scores.sh)` — a genuine exact literal (no `:*`
// tail), distinct from the wider gateAllow `:*`-tail grant for the same
// script (deliberately left out of EXACT_LITERALS above; see the RIDERS
// comment). This list is ONLY for the structural check below, which scans
// project-level ALLOW, not the worker-profile gateAllow the RIDERS check scans.
// The vm-runner chief control, five exact literals (no `:*`).
const PROJECT_EXACT_LITERALS = [
  'bash scripts/cr/cr-scores.sh',
  'bash scripts/handover/chief-kit/vm-runner.sh on',
  'bash scripts/handover/chief-kit/vm-runner.sh on --vms 1',
  'bash scripts/handover/chief-kit/vm-runner.sh on --vms 2',
  'bash scripts/handover/chief-kit/vm-runner.sh off',
  'bash scripts/handover/chief-kit/vm-runner.sh status',
  'bash scripts/ci/gcp-runners.sh down',
  'bash scripts/ci/gcp-runners.sh status',
];

test('every path-naming Bash allow rule is a per-file literal, a step-0 literal or an enumerated quiet-run suite rule', () => {
  const pathRules = ALLOW.map((r) => /^Bash\(([\s\S]*)\)$/.exec(r)[1])
    .filter((b) => /(^|\s)(\.\/)?(scripts|tests|marketplace|templates)\//.test(b));
  assert.ok(pathRules.length > 10, 'anti-vacuity: expected the per-script rules');
  for (const body of pathRules) {
    if (STEP0.includes(body) || EXACT_LITERALS.includes(body) || PROJECT_EXACT_LITERALS.includes(body) || QUIET_SUITE.test(body) || QMD_BOUNDED.test(body)) continue;
    assert.match(body, LITERAL_FILE, `not a per-file literal rule: ${body}`);
    assert.ok(!body.includes('..') && !body.includes('//'), `path trick in rule: ${body}`);
    assert.ok(!TRUST_DIR.test(body), `trust-root prefix rule: ${body}`);
  }
});

test('vm-runner.sh is allowed by exactly its five literals and never a wildcard', () => {
  const vm = PROJECT_EXACT_LITERALS.filter((l) => l.includes('vm-runner.sh'));
  assert.equal(vm.length, 5, 'anti-vacuity: five vm-runner literals');
  for (const lit of vm) assert.ok(ALLOW.includes(`Bash(${lit})`), `missing allow rule: ${lit}`);
  const rules = ALLOW.filter((r) => r.includes('vm-runner.sh'));
  assert.deepEqual(rules.sort(), vm.map((l) => `Bash(${l})`).sort(), 'only the five literals may name vm-runner.sh');
  for (const r of rules) assert.ok(!/[*:]/.test(r.replace(/^Bash\(/, '')), `wildcard in vm-runner rule: ${r}`);
});

test('the project list carries every gateAllow quiet-run suite rule, so a console runs suites as a worker does', () => {
  for (const rule of REG.gateAllow.filter((r) => r.includes('quiet-run.sh suite'))) {
    assert.ok(ALLOW.includes(rule), `missing from .claude/settings.json: ${rule}`);
  }
});

// Printed form (I2, part 1): a chief types a printed GO, ready-check or ready-go command
// as-is, so the printed form must be the relative `bash scripts/...` shape a project
// allow rule matches: no cd, timeout, VAR= prefix or absolute path (those fall to the
// auto-mode classifier, which refuses a merge-path GO). The hit set is mechanical:
// a backticked span starting `bash ` that names one of the three scripts in any text
// file under docs/, marketplace/ or scripts/, a `NEXT:` or `GO ` printf under scripts/,
// and the NEXT lines of a real ready-go run.
const CHIEF_KIT_SCRIPT = /chief-kit\/(go|ready-check|ready-go)\.sh/;
const NOT_PRINTED_FORM = /^(cd|timeout|nohup|env|[A-Za-z_][A-Za-z0-9_]*=)\b|^bash\s+["'`]?[/~$<]/;
function printedFormProblems(command) {
  const problems = [];
  if (NOT_PRINTED_FORM.test(command)) problems.push('leading cd, timeout, VAR= or absolute path');
  if (!/^bash scripts\/handover\/chief-kit\/(go|ready-check|ready-go)\.sh( |$)/.test(command)) problems.push('not the relative bash scripts/handover/chief-kit/<script> form');
  if (matching(ALLOW, command).length !== 1) problems.push(`matches ${matching(ALLOW, command).length} project allow rules, not 1`);
  return problems;
}
const gitLines = (args) => execFileSync('git', args, { cwd: REPO_ROOT, encoding: 'utf8' }).split('\n').filter(Boolean);
// A hit is excluded only by an entry here: { file, text (a substring of the span), reason }.
// None today: every backticked bash span naming the three scripts in docs/, marketplace/
// and scripts/ is a printed command.
const SPAN_EXCLUDES = [];
const SCAN_ROOTS = ['docs', 'marketplace', 'scripts'];
const SPAN_RE = /`((?:(?:cd \S+ && |timeout \d+ |[A-Za-z_]\w*=\S+ ))*bash [^`]+)`/g;
// the backticked spans of one text that start with `bash ` (after an optional cd, timeout or VAR= prefix)
// and name one of the three scripts, each with its line number
function spansIn(text, scriptRe = CHIEF_KIT_SCRIPT) {
  const out = [];
  for (const m of text.matchAll(SPAN_RE)) {
    const command = m[1].replace(/\s+/g, ' ').trim();
    if (scriptRe.test(command)) out.push({ line: text.slice(0, m.index).split('\n').length, command });
  }
  return out;
}
const docSpans = (scriptRe = CHIEF_KIT_SCRIPT, roots = SCAN_ROOTS, excludes = SPAN_EXCLUDES) => {
  const out = [];
  // every tracked text file under the roots that names one of the scripts
  for (const f of gitLines(['grep', '-I', '-l', '-E', scriptRe.source, '--', ...roots])) {
    for (const { line, command } of spansIn(readFileSync(join(REPO_ROOT, f), 'utf8'), scriptRe)) {
      if (excludes.some((x) => x.file === f && command.includes(x.text))) continue;
      out.push({ where: `${f}:${line}`, command });
    }
  }
  return out;
};
// the NEXT:/GO printf formats under scripts/: %q becomes a word, %s a separate argument
// a plain directory listing filtered here: no wildcard pathspec, so the result does not depend on the git version or pathspec env
const printingShellFiles = () => {
  const files = gitLines(['ls-files', '--', 'scripts']).filter((f) => f.endsWith('.sh') && !/\/test-[^/]*\.sh$/.test(f) && !f.includes('/tests/'));
  assert.ok(files.includes('scripts/handover/chief-kit/ready-go.sh'), `anti-vacuity: ready-go.sh missing from ${files.length} listed scripts`);
  return files;
};
const printfNextCommands = () => {
  const out = [];
  for (const f of printingShellFiles()) {
    readFileSync(join(REPO_ROOT, f), 'utf8').split('\n').forEach((line, i) => {
      const m = /printf '((?:NEXT:|GO )[^']*)'/.exec(line);
      const cmd = m && /\bbash \S*(?:go|ready-check|ready-go)\.sh.*$/.exec(m[1].replace(/%q/g, 'X').replace(/%s/g, ' X').replace(/ +/g, ' '));
      if (cmd) out.push({ where: `${f}:${i + 1}`, command: cmd[0].replace(/\\n$/, '').trim() });
    });
  }
  return out;
};
// a real ready-go.sh run over stubs (ready-check, gh, jira, trust list): its NEXT lines
function readyGoNextCommands() {
  const dir = mkdtempSync(join(tmpdir(), 'ready-go-allow-'));
  try {
    const kit = join(dir, 'scripts', 'handover', 'chief-kit');
    const lib = join(dir, 'scripts', 'lib');
    mkdirSync(kit, { recursive: true });
    mkdirSync(lib, { recursive: true });
    copyFileSync(join(REPO_ROOT, 'scripts/handover/chief-kit/ready-go.sh'), join(kit, 'ready-go.sh'));
    copyFileSync(join(REPO_ROOT, 'scripts/lib/git-clean.sh'), join(lib, 'git-clean.sh'));
    copyFileSync(join(REPO_ROOT, 'scripts/lib/gate-repo-resolver.sh'), join(lib, 'gate-repo-resolver.sh'));
    writeFileSync(join(kit, 'ready-check.sh'), 'echo "[PASS] 7. coverage"\necho "READY-CHECK PASS"\n');
    writeFileSync(join(lib, 'go-gate.sh'), 'trust_path_check() { printf "%s\\n" "${STUB_TRUST:-none}"; }\n');
    writeFileSync(join(dir, 'gh'), '#!/usr/bin/env bash\ncase "$*" in\n*nameWithOwner*) echo o/r;;\n*defaultBranchRef*) echo main;;\n*title*) echo "fix(x): [HIMMEL-1] t";;\nesac\n', { mode: 0o755 });
    writeFileSync(join(dir, 'jira'), '#!/usr/bin/env bash\nprintf "%s\\tTask\\tIn Review\\tsummary\\n" "$2"\n', { mode: 0o755 });
    const out = [];
    for (const trust of ['none', 'hit scripts/ci/x.sh']) {
      const r = spawnSync(BASH_BIN, [join(kit, 'ready-go.sh'), '--contract', 'no', '77', 'a'.repeat(40)], {
        encoding: 'utf8',
        env: { ...hostEnv, READY_GO_ANCHOR: dir, GH_CMD: join(dir, 'gh'), JIRA_CMD: join(dir, 'jira'), STUB_TRUST: trust },
      });
      for (const line of r.stdout.split('\n')) {
        const m = /^NEXT:.*?(bash \S+go\.sh.*)$/.exec(line);
        if (m) out.push({ where: `ready-go.sh run (trust ${trust.split(' ')[0]})`, command: m[1].replaceAll(dir, '<tmp>') });
      }
    }
    return out;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test('every printed GO, ready-check and ready-go command matches one chief allow pattern', () => {
  const spans = docSpans();
  const printfs = printfNextCommands();
  const runs = readyGoNextCommands();
  assert.ok(spans.length >= 4, `anti-vacuity: expected the docs spans, got ${spans.length}`);
  assert.ok(printfs.length >= 2, `anti-vacuity: expected the ready-go printf formats, got ${printfs.length}`);
  assert.equal(runs.length, 2, 'anti-vacuity: a plain and a trust-hit NEXT line from the real run');
  const bad = [];
  for (const { where, command } of [...spans, ...printfs, ...runs]) {
    const problems = printedFormProblems(command);
    if (problems.length) bad.push(`${where}: ${command}\n    ${problems.join('; ')}`);
  }
  assert.deepEqual(bad, [], `printed commands no chief allow rule matches:\n${bad.join('\n')}`);
});

test('the printed-form check refuses a leading cd, timeout, VAR= or absolute path', () => {
  for (const command of [
    'cd /x && bash scripts/handover/chief-kit/go.sh 1 a',
    'timeout 90 bash scripts/handover/chief-kit/ready-check.sh 1 a',
    'X=1 bash scripts/handover/chief-kit/go.sh 1 a',
    'bash /abs/scripts/handover/chief-kit/go.sh 1 a',
    'bash <anchor>/scripts/handover/chief-kit/go.sh 1 a',
  ]) assert.notDeepEqual(printedFormProblems(command), [], command);
  assert.deepEqual(printedFormProblems('bash scripts/handover/chief-kit/go.sh --contract no 1 a'), []);  // a prefixed span in any scanned file is a hit, whatever the file type
  // (the fixture is assembled so this file carries no backticked span of its own)
  const tick = String.fromCharCode(96);
  const hits = spansIn(['see ', tick, 'timeout 90 bash scripts/handover/chief-kit/go.sh 1 a', tick, ' and ', tick, 'cd /x && bash scripts/handover/chief-kit/ready-check.sh 1 a', tick].join(''));
  assert.equal(hits.length, 2);
  for (const { command } of hits) assert.notDeepEqual(printedFormProblems(command), [], command);
});

// Capability tags (I4): the registry owns every himmel-script rule, the project file mirrors it.
const CAPABILITIES = ['go', 'merge', 'ship', 'fleet', 'release', 'infra', 'housekeeping'];
test('every himmel-script rule in .claude/settings.json is a registry rule with a capability', () => {
  const rules = ALLOW.filter((r) => /\b(scripts|templates)\//.test(r));
  assert.ok(rules.length > 40, `anti-vacuity: expected the himmel-script rules, got ${rules.length}`);
  const untagged = rules.filter((r) => !CAPABILITIES.includes(REG.ruleCapabilities?.[r]));
  assert.deepEqual(untagged, [], `rules with no registry capability:\n${untagged.join('\n')}`);
});

// Printed merge form (I2, part 2): a merge-on-green or merge-fork-pr command is typed as printed, so
// it must match one allow rule of the profile it is printed for: chief text the chief's rendered
// chiefAllow (relative form, run from the checkout root), worker text the worker's rendered rules
// (the anchor-absolute twin, with the doc placeholder replaced by a validated primary path).
const MERGE_SCRIPT = /handover\/(merge-on-green|merge-fork-pr)\.sh/;
const MERGE_SCAN_ROOTS = ['docs', 'marketplace'];
// A span is excluded only by an entry here: the span names a shape on purpose, as a counter-example.
const MERGE_SPAN_EXCLUDES = [
  { file: 'docs/internals/enforcement.md', text: 'VAR=x bash scripts/handover/merge-on-green.sh', reason: 'counter-example: a VAR= prefix can never match an allow rule' },
  { file: 'docs/internals/hermes-guardrail-parity.md', text: 'ARMAUTOMERGE=1 bash', reason: 'names the env-prefix shape a guard refuses' },
  { file: 'docs/handover/afk-mode.md', text: 'bash scripts/handover/merge-on-green.sh', reason: 'names the retired relative rule as retired' },
];
// Docs a worker reads and types from; every other scanned doc is chief-facing.
const WORKER_FACING_DOCS = ['docs/handover/worker-brief-template.md', 'docs/handover/worker-preface.md', 'docs/handover/afk-mode.md'];
const MERGE_ANCHOR = '/home/u/himmel';
const CHIEF_RENDERED_ALLOW = resolveProfile(REG, 'chief', { installed: [] }).permissions?.allow ?? [];
const WORKER_RENDERED_ALLOW = [...ALLOW, ...resolveProfile(REG, 'worker-impl', { installed: [], anchor: MERGE_ANCHOR }).permissions.allow];
function mergePrintfCommands() {
  const out = [];
  for (const f of printingShellFiles()) {
    readFileSync(join(REPO_ROOT, f), 'utf8').split('\n').forEach((line, i) => {
      const fmt = /printf '(GO [^']*bash %q[^']*)'/.exec(line);
      const script = MERGE_SCRIPT.exec(line);
      if (!fmt || !script) return;
      const typed = fmt[1].replace('%q', `<anchor>/scripts/handover/${script[1]}.sh`).replace(/%q/g, 'X').replace(/%s/g, '').replace(/ +/g, ' ');
      out.push({ where: `${f}:${i + 1}`, command: /bash .*$/.exec(typed)[0].trim(), worker: true });
    });
  }
  return out;
}
function mergePrintedProblems({ command, worker }) {
  const problems = [];
  if (/^(cd|timeout|nohup|env|[A-Za-z_][A-Za-z0-9_]*=)\b/.test(command)) problems.push('leading cd, timeout or VAR= prefix');
  const typed = worker ? command.replaceAll('<anchor>', MERGE_ANCHOR) : command;
  const rules = worker ? WORKER_RENDERED_ALLOW : CHIEF_RENDERED_ALLOW;
  if (matching(rules, typed).length < 1) problems.push(`matches no ${worker ? 'worker' : 'chief'} allow rule`);
  return problems;
}

test('every printed merge-on-green and merge-fork-pr command matches one allow pattern of the profile it is printed for', () => {
  const spans = docSpans(MERGE_SCRIPT, MERGE_SCAN_ROOTS, MERGE_SPAN_EXCLUDES).map((s) => ({ ...s, worker: WORKER_FACING_DOCS.includes(s.where.split(':')[0]) }));
  const printfs = mergePrintfCommands();
  assert.ok(spans.some((s) => s.worker) && spans.some((s) => !s.worker), 'anti-vacuity: worker-facing and chief-facing doc spans');
  assert.ok(spans.length >= 4, `anti-vacuity: expected the doc spans, got ${spans.length}`);
  assert.equal(printfs.length, 2, 'anti-vacuity: the worker GO message go-deliver.sh words for go.sh, auto-go, verdict-go and go-batch, with and without --go');
  const bad = [];
  for (const hit of [...spans, ...printfs]) {
    const problems = mergePrintedProblems(hit);
    if (problems.length) bad.push(`${hit.where}: ${hit.command}\n    ${problems.join('; ')}`);
  }
  assert.deepEqual(bad, [], `printed merge commands no allow rule of their profile matches:\n${bad.join('\n')}`);
});

test('the merge printed-form check refuses the retired relative worker spelling and an absolute chief spelling', () => {
  assert.notDeepEqual(mergePrintedProblems({ command: 'bash scripts/handover/merge-on-green.sh --jira-transition', worker: true }), []);
  assert.notDeepEqual(mergePrintedProblems({ command: 'bash <anchor>/scripts/handover/merge-fork-pr.sh o/r 1 a', worker: false }), []);
  assert.notDeepEqual(mergePrintedProblems({ command: 'timeout 90 bash scripts/handover/merge-on-green.sh 1', worker: false }), []);
  assert.deepEqual(mergePrintedProblems({ command: 'bash <anchor>/scripts/handover/merge-on-green.sh --jira-transition --go f', worker: true }), []);
  assert.deepEqual(mergePrintedProblems({ command: 'bash scripts/handover/merge-fork-pr.sh o/r 1 a', worker: false }), []);
});

const DENY = SETTINGS.permissions.deny.filter((r) => r.startsWith('Bash('));
const RTK_TWINS = ['git', 'gh', 'find', 'grep', 'ls', 'read', 'npm', 'npx', 'pip install', 'bun test', 'recall', 'gain']
  .map((v) => `Bash(rtk ${v} *)`);

test('the project file carries no blanket rtk rule and every rtk allow rule is a named twin', () => {
  assert.ok(!SETTINGS.permissions.allow.includes('Bash(rtk *)'), 'Bash(rtk *) is as wide as bash *');
  const rtk = ALLOW.filter((r) => r.startsWith('Bash(rtk '));
  assert.deepEqual([...rtk].sort(), [...RTK_TWINS].sort());
});

for (const command of ['rtk proxy bash -c x', 'rtk run x', 'rtk bypass x', 'rtk err x', 'rtk test x', 'rtk summary x', 'rtk curl https://x']) {
  test(`no project allow rule matches an rtk subcommand that runs an arbitrary command: ${command}`, () => {
    assert.deepEqual(matching(ALLOW, command), []);
  });
}

const GRAPHQL_HIDDEN = [
  "api graphql -f query='mutation { mergePullRequest(input:{}) { clientMutationId } }'",
  'api graphql -F query=@q.gql',
  'api graphql --input q.json',
  'api graphql -f query="$Q"',
  "api /graphql -f query='mutation{x}'",
  "api -X POST graphql -f query='mutation{x}'",
];
for (const prefix of ['gh', 'rtk gh']) {
  for (const tail of GRAPHQL_HIDDEN) {
    const command = `${prefix} ${tail}`;
    test(`a GraphQL mutation or hidden query matches a deny rule: ${command}`, () => {
      assert.ok(matching(DENY, command).length > 0, `no deny rule matches ${command}`);
    });
  }
  const read = `${prefix} api graphql -f query='query { repository(owner:"o", name:"r") { pullRequest(number:1) { state } } }'`;
  test(`a plain inline GraphQL read matches no deny rule and is allowed: ${read}`, () => {
    assert.deepEqual(matching(DENY, read), []);
    assert.ok(matching(ALLOW, read).length > 0, `no allow rule matches ${read}`);
  });
}

test('qmd runs through qmd-bounded.sh verb rules, and dispatch-trusted has a project rule', () => {
  for (const verb of ['query', 'search', 'vsearch', 'get', 'multi-get', 'ls', 'status']) {
    assert.ok(ALLOW.includes(`Bash(bash scripts/lib/qmd-bounded.sh ${verb}:*)`), `missing qmd-bounded ${verb}`);
  }
  assert.ok(matching(ALLOW, 'bash scripts/lib/qmd-bounded.sh query -c luna "x"').length > 0);
  assert.deepEqual(matching(ALLOW, 'bash scripts/lib/qmd-bounded.sh/../../cr/x.sh'), []);
  assert.deepEqual(matching(ALLOW, 'qmd query x'), []);
  assert.ok(matching(ALLOW, 'bash scripts/hermes/dispatch-trusted.sh --x').length > 0);
});

test('a worker session auto-allows clear-cr-marker through gateAllow', () => {
  assert.ok(matching(WORKER_SESSION_ALLOW, 'bash scripts/cr/clear-cr-marker.sh').length > 0);
});
