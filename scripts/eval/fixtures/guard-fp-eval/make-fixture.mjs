import { mkdirSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const [out, mode] = process.argv.slice(2);
const logs = [], noisy = [], quiet = [];
const TOKEN = 'ghp_' + 'abcdefghijklmnopqrstuvwxyz0123456789';
const row = (ts, session, callId, tool, member) => JSON.stringify({ ts, v: 1, origin: 'production', event: 'PreToolUse', session, callId, tool, invocation: callId.slice(-12).padStart(12, '0'),
  exit: 2, elapsed: 5, members: [{ member, occurrence: 1, outcome: 'deny', reason: 'RULE', elapsed: 2, denyLine: `blocked, token ${TOKEN}` }] });
const call = (mid, id, command) => JSON.stringify({ type: 'assistant', message: { id: mid, usage: { input_tokens: 1, output_tokens: 1 }, content: [{ type: 'tool_use', id, name: 'Bash', input: { command } }] } });
const result = (id, error, body) => JSON.stringify({ type: 'user', message: { content: [{ type: 'tool_result', tool_use_id: id, is_error: error, content: body }] } });
const stamp = (n) => `2026-12-05T10:${String(Math.floor(n / 60)).padStart(2, '0')}:${String(n % 60).padStart(2, '0')}.000Z`;

const LEAKS = [
  `curl https://deploy:${'URLPASSWD1'}@git.example.com/repo.git`,
  ['curl', '-u', 'admin:CURLPASSWD2', 'https://api.example.com/v1'].join(' '),
  'curl -H "PRIVATE-TOKEN: PRIVTOK3" https://gitlab.example.com/api/v4',
  'curl -H "X-Api-Key: APIKEY4" https://api.example.com/v1',
  `curl -d '{"password":"JSONPASS5"}' https://api.example.com/login`,
  'mysql -pMYSQLPW6 -u root appdb',
  'sshpass -p SSHPW7 ssh deploy@host.example.com',
  'echo B64LEAK8/ABCD+efgh0123456789 | base64 -d',
  'git log -S PICKSECRET9',
  'FIRSTTOK10 --version',
  '/opt/BASENAMESEC11/run.sh deploy',
  'git SUBCMDSEC14 status',
  'npx PRIVPKG15 build',
];
const leaky = mode === 'leaks';
const noisyName = leaky ? 'leaky-guard.sh' : 'noisy-guard.sh';
if (mode !== 'clean') {
  for (let i = 0; i < 130; i++) {
    const cmd = leaky ? LEAKS[i % LEAKS.length] : i === 129 ? `curl -H "Authorization: Bearer ${TOKEN}" GITHUB_TOKEN=${TOKEN} /srv/item-${i}` : `ls /srv/item-${i}`;
    logs.push(row(stamp(i), 'sess-noisy', `toolu_n${i}`, 'Bash', noisyName));
    noisy.push(call(`msg_n${i}a`, `toolu_n${i}`, cmd), result(`toolu_n${i}`, true, 'PreToolUse:Bash hook error: blocked'),
      call(`msg_n${i}b`, `toolu_n${i}x`, leaky ? `${cmd} -x` : `ls /srv/item-${i} -la`), result(`toolu_n${i}x`, false, 'ok'));
  }
}
for (let i = 0; i < 5; i++) {
  logs.push(row(stamp(200 + i), 'sess-quiet', `toolu_q${i}`, 'Bash', 'quiet-guard.sh'));
  quiet.push(call(`msg_q${i}a`, `toolu_q${i}`, `rm -rf /srv/scratch-${i}`), result(`toolu_q${i}`, true, 'PreToolUse:Bash hook error: blocked'),
    call(`msg_q${i}b`, `toolu_q${i}x`, 'echo moving on'), result(`toolu_q${i}x`, false, 'moving on'));
}
const proj = join(out, 'claude', 'projects', '-proj');
mkdirSync(proj, { recursive: true });
writeFileSync(join(out, 'hook-runs.jsonl'), `${logs.join('\n')}\n`);
if (noisy.length) writeFileSync(join(proj, 'sess-noisy.jsonl'), `${noisy.join('\n')}\n`);
writeFileSync(join(proj, 'sess-quiet.jsonl'), `${quiet.join('\n')}\n`);
