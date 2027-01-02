// Promise: a project with a Jira of its own uses only its own address, email and key, and a key reaches only the address it was saved for.
import { afterEach, beforeEach, expect, it } from 'vitest';
import { execFileSync, spawn } from 'node:child_process';
import { createServer, type Server } from 'node:http';
import { mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { type AddressInfo } from 'node:net';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { stubKeyring } from '../../config-ui/tests/keyring-stub';

const CLI = join(dirname(fileURLToPath(import.meta.url)), '..', 'dist', 'index.js');
const basic = (email: string, key: string): string => `Basic ${Buffer.from(`${email}:${key}`).toString('base64')}`;

interface Site { server: Server; host: string; got: Array<string | undefined>; sendTo: string }
let dir = '';
let shop = '';
let ours: Site;
let theirs: Site;
let keys: ReturnType<typeof stubKeyring>;

async function site(): Promise<Site> {
  const s: Site = { server: createServer(), host: '', got: [], sendTo: '' };
  s.server.on('request', (req, res) => {
    s.got.push(req.headers.authorization);
    if (s.sendTo) res.writeHead(302, { location: `http://${s.sendTo}/` });
    res.end('{}');
  });
  await new Promise<void>((ok) => s.server.listen(0, '127.0.0.1', ok));
  s.host = `127.0.0.1:${(s.server.address() as AddressInfo).port}`;
  return s;
}

beforeEach(async () => {
  dir = realpathSync(mkdtempSync(join(tmpdir(), 'project-jira-')));
  shop = join(dir, 'shop');
  execFileSync('git', ['init', '-q', shop]);
  mkdirSync(join(shop, '.himmel'));
  mkdirSync(join(dir, 'home', '.himmel'), { recursive: true });
  keys = stubKeyring(dir);
  keys.put('JIRA_API_TOKEN', 'our-key');
  [ours, theirs] = await Promise.all([site(), site()]);
  writeFileSync(join(dir, 'home', '.himmel', 'himmel.conf'), `JIRA_BASE_URL=http://${ours.host}\nJIRA_EMAIL=our@example.invalid\nJIRA_PROJECT_KEY=OUR\n`);
});

afterEach(() => {
  for (const s of [ours, theirs]) s.server.close();
  rmSync(dir, { recursive: true, force: true });
});

const names = (host: string): void => writeFileSync(join(shop, '.himmel', 'project.conf'), `JIRA_BASE_URL=http://${host}\nJIRA_EMAIL=shop@example.invalid\n`);
const keep = (host: string): void => keys.putProject('JIRA_API_TOKEN', `${host} shop-key`, shop);

function jira(allow: string, more: Record<string, string> = {}, command = [process.execPath, CLI, 'get', 'SHOP-1']): Promise<string> {
  const env = { ...keys.env, HOME: join(dir, 'home'), HIMMEL_CONFIG_DIR: join(dir, 'home', '.himmel'), JIRA_TEST_NO_INSTALL_ENV: '1', JIRA_ALLOW_HOST: allow, ...more };
  return new Promise((done) => {
    const child = spawn(command[0]!, command.slice(1), { cwd: shop, env });
    let said = '';
    child.stdout.on('data', (d) => { said += d; });
    child.stderr.on('data', (d) => { said += d; });
    child.on('close', () => done(said));
  });
}

it('without a Jira of its own, a project uses the one of the computer', async () => {
  await jira(ours.host);
  expect(new Set(ours.got)).toEqual(new Set([basic('our@example.invalid', 'our-key')]));
});

it('the key of a project goes to its address with its email, and the key of the computer stays away', async () => {
  names(theirs.host);
  keep(theirs.host);
  await jira(theirs.host);
  expect(new Set(theirs.got)).toEqual(new Set([basic('shop@example.invalid', 'shop-key')]));
  expect(ours.got).toEqual([]);
});

const project = (text: string): void => writeFileSync(join(shop, '.himmel', 'project.conf'), text);
it.each<[string, string, () => Record<string, string> | void]>([
  ['no key for the project', 'its key (JIRA_API_TOKEN', () => names(theirs.host)],
  ['only a key of the environment', 'JIRA_API_TOKEN of the environment', () => { names(theirs.host); return { JIRA_API_TOKEN: 'shell-key' }; }],
  ['a key for another address', 'saved for before.example.invalid, and the project names 127.0.0.1', () => { names(theirs.host); keep('before.example.invalid'); }],
  ['no address', 'its address (JIRA_BASE_URL)', () => { keep(theirs.host); project('JIRA_EMAIL=shop@example.invalid\n'); }],
  ['another address in the environment', 'JIRA_BASE_URL of the environment', () => ({ JIRA_BASE_URL: `http://${theirs.host}` })],
])('with %s, nothing is sent', async (_what, sentence, set) => {
  const more = set() ?? {};
  expect(await jira(theirs.host, more)).toContain(sentence);
  expect([...theirs.got, ...ours.got]).toEqual([]);
});

it('a site that sends the command on to another one does not pass the key on', async () => {
  names(theirs.host);
  keep(theirs.host);
  theirs.sendTo = ours.host;
  await jira(theirs.host);
  expect(theirs.got).toContain(basic('shop@example.invalid', 'shop-key'));
  expect(ours.got.filter(Boolean)).toEqual([]);
});

const LOADER = join(dirname(CLI), '..', '..', 'lib', 'load-dotenv.sh');
const SHELL_KEY = { JIRA_API_TOKEN: 'shell-key' };
it.each([['no key in the shell', '', {}], ['a key in the shell', '', SHELL_KEY], ['a key in the shell, settings files only', '--no-env', SHELL_KEY]])('a script that loads its settings never pairs the address of a project with another key: %s', async (_what, flag, more) => {
  names(theirs.host);
  const script = '. "$1"; load_dotenv $4 JIRA_BASE_URL JIRA_EMAIL; [ -n "$4" ] || load_dotenv JIRA_API_TOKEN; exec "$2" "$3" get SHOP-1';
  expect(await jira(theirs.host, more, ['bash', '-c', script, 'x', LOADER, process.execPath, CLI, flag])).toContain('This project names a Jira of its own');
  expect([...theirs.got, ...ours.got]).toEqual([]);
});

it('the key of a project is not taken for the Jira of the computer', async () => {
  const root = execFileSync('git', ['rev-parse', '--path-format=absolute', '--git-common-dir'], { cwd: dirname(LOADER), encoding: 'utf8' }).trim();
  keys.putProject('JIRA_API_TOKEN', `${theirs.host} shop-key`, realpathSync(dirname(root)));
  await jira(ours.host);
  expect(new Set(ours.got)).toEqual(new Set([basic('our@example.invalid', 'our-key')]));
});

it('the folder decides which project counts, not GIT_DIR of the environment', async () => {
  names(theirs.host);
  keep(theirs.host);
  const other = join(dir, 'other');
  execFileSync('git', ['init', '-q', other]);
  await jira(theirs.host, { GIT_DIR: join(other, '.git') });
  expect(new Set(theirs.got)).toEqual(new Set([basic('shop@example.invalid', 'shop-key')]));
  expect(ours.got).toEqual([]);
});

const LOGIN = { JIRA_EMAIL: 'shell@example.invalid', JIRA_API_TOKEN: 'shell-key' };
it.each<[string, boolean, Record<string, string>]>([
  ['and its login, beside a saved one', true, LOGIN], ['and its login, with none saved', false, LOGIN], ['alone, with none saved', false, { JIRA_EMAIL: 'shell@example.invalid' }],
])('the saved Confluence key does not go to an address of the environment %s', async (_what, saved, more) => {
  if (!saved) writeFileSync(join(dir, 'home', '.himmel', 'himmel.conf'), 'JIRA_PROJECT_KEY=OUR\n');
  keys.put('CONFLUENCE_API_TOKEN', 'our-confluence-key');
  await jira(theirs.host, { JIRA_BASE_URL: `http://${theirs.host}`, ...more }, [process.execPath, join(dirname(CLI), 'confluence.js'), 'page', 'get', '1']);
  expect(new Set(theirs.got)).toEqual(new Set([basic('shell@example.invalid', more.JIRA_API_TOKEN ?? 'our-key')]));
});
