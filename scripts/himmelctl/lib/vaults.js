'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const { resolveBash } = require('./helpers.js');

const FOLDER = 'Himmel';
const MARKER = '.himmel';
const TEMPLATE = ['templates', 'luna-second-brain'];
const STRUCTURE = ['00-Inbox', '10-Projects', '20-Areas', '30-Resources', '40-Archive', '50-Journal', '60-Maps', '_Templates'];
const LEFT_OUT = [path.join('40-Archive', 'himmel'), path.join('40-Archive', 'personal')];
const NOTES_HOOK = 'project-notes.sh';
const root = path.join(__dirname, '..', '..', '..');
const lib = path.join(root, 'scripts', 'lib');

const isDir = (p) => Boolean(fs.statSync(p, { throwIfNoEntry: false })?.isDirectory());

function knownVaults({ home = os.homedir(), platform = process.platform, env = process.env } = {}) {
  const list = platform === 'darwin'
    ? path.join(home, 'Library', 'Application Support', 'obsidian', 'obsidian.json')
    : path.join(env.XDG_CONFIG_HOME || path.join(home, '.config'), 'obsidian', 'obsidian.json');
  if (!fs.existsSync(list)) return [];
  let vaults;
  try {
    vaults = Object.values(JSON.parse(fs.readFileSync(list, 'utf8')).vaults || {});
  } catch {
    return null;
  }
  return vaults
    .filter((v) => v && typeof v.path === 'string' && isDir(v.path))
    .sort((a, b) => (b.ts || 0) - (a.ts || 0))
    .map((v) => ({ name: path.basename(v.path), path: v.path }));
}

function isStampedLunaVault(vaultPath) {
  const stampFile = path.join(vaultPath, '.vault-template.json');
  let raw;
  try {
    raw = fs.readFileSync(stampFile, 'utf8');
  } catch (_e) {
    return false;
  }
  try {
    const obj = JSON.parse(raw);
    return Boolean(obj) && obj.template === 'luna-second-brain';
  } catch (_e) {
    return false;
  }
}

function ownFolder(vault, name = FOLDER) {
  if (!/^[^./\\\p{Cc}][^/\\\p{Cc}]*$/u.test(name)) return { error: `"${name}" cannot be the name of a folder` };
  const folder = path.join(vault, name);
  if (!fs.lstatSync(folder, { throwIfNoEntry: false })) return { folder, state: 'new' };
  if (isDir(folder) && fs.existsSync(path.join(folder, MARKER))) return { folder, state: 'ours' };
  return { folder, state: 'taken', error: `${folder} is there already and is not Himmel's. Nothing was written. Choose another folder name` };
}

const projectSettings = (project) => path.join(project, '.claude', 'settings.local.json');
const notesBase = (home = os.homedir()) => path.join(home, 'Notes');
const git = (...args) => spawnSync('git', args, { encoding: 'utf8' });

function cloneAddress(source) {
  const m = /^(?:https:\/\/|ssh:\/\/git@|git@)?([\w.-]+\.[a-z]+)[/:]((?:[\w.-]+\/)+)([\w-][\w.-]*?)(?:\.git)?\/?$/i.exec(source);
  if (!m || fs.existsSync(source)) return null;
  return { url: /^(https|ssh|git@)/.test(source) ? source : `https://${source}`, name: m[3] };
}

function hasRemote(folder) {
  const r = git('-C', folder, 'remote');
  return r.status === 0 && r.stdout.trim() !== '';
}

const isTop = (folder) => git('-C', folder, 'rev-parse', '--show-prefix').stdout.trim() === '';

function readFolders(vault, read) {
  for (const r of read) {
    const at = path.relative(vault, path.resolve(vault, r));
    if (at.startsWith('..') || path.isAbsolute(at) || !isDir(path.join(vault, at))) return { error: `there is no folder ${r} in ${vault}` };
  }
  return { read: read.map((r) => path.relative(vault, path.resolve(vault, r)) || '.') };
}

function sourceOf(source) {
  const clone = source ? cloneAddress(source) : null;
  const vault = clone ? path.join(notesBase(), clone.name) : path.resolve(source || notesBase());
  if (clone && fs.existsSync(vault) && git('-C', vault, 'remote', 'get-url', 'origin').stdout.trim() !== clone.url) {
    return { error: `${vault} is there already and is not a copy of ${clone.url}. Nothing was written` };
  }
  const fetch = Boolean(clone) && !fs.existsSync(vault);
  const made = vault === notesBase();
  if (!fetch && !made && !isDir(vault)) return { error: `there is no folder ${vault}` };
  return { vault, made, clone: fetch ? clone.url : null };
}

function homeOf({ vault, made, shared }, { name, bare }) {
  const structure = made && !bare && !name && (!fs.existsSync(vault) || fs.readdirSync(vault).length === 0);
  const base = shared || made ? notesBase() : vault;
  if (structure) return { folder: base, state: 'new', structure };
  return { structure, ...(!name && fs.existsSync(path.join(base, MARKER)) ? { folder: base, state: 'ours' } : ownFolder(base, name)) };
}

const PLAN = { read: [], team: false, pull: false, sessions: true, weekly: false, bare: false, also: [] };

function plan(source, choices = {}) {
  const c = { ...PLAN, ...choices };
  const at = sourceOf(source);
  if (at.error) return at;
  const { vault, clone } = at;
  if (!clone && isStampedLunaVault(vault)) return { vault, folder: vault, state: 'template', shared: false, read: [], also: [], sessions: c.sessions };
  const shared = Boolean(clone) || hasRemote(vault);
  if (!shared && (c.team || c.pull)) return { error: `${vault} is not a git repository with a remote, so there is no team to share it with` };
  if (!clone && c.pull && !isTop(vault)) return { error: `${vault} is only a part of a git repository, so Himmel does not pull it` };
  const home = homeOf({ ...at, shared }, c);
  if (home.error) return home;
  const missing = c.also.find((other) => path.basename(other) !== other || !fs.existsSync(path.join(projectsOf(home.folder), other, MARKER)));
  if (missing !== undefined) return { error: `there are no notes of a project ${missing} in ${projectsOf(home.folder)}` };
  const place = c.team ? ownFolder(vault, c.name) : home;
  if (place.error) return place;
  const picked = clone ? { read: c.read } : readFolders(vault, c.read);
  if (picked.error) return picked;
  const { team, pull, sessions, weekly, also } = c;
  return { vault, clone, home: home.folder, folder: place.folder, state: place.state, shared, team, pull, sessions, weekly, structure: home.structure, also, read: picked.read };
}

const README = `# Himmel

Himmel made this folder. It writes only in here.

- "For all projects.md" is yours: what holds for you in every project. Your agents read it.
- "projects" has one folder for each project: a page about it, and a note for each session.
- "shared" is for what more than one project needs.

To take it out, run in the project: himmelctl vault disconnect. All notes stay.
`;
const PERSONAL = `# For all projects

What holds for you in every project, such as "I use pnpm". Your agents read this page when a session starts.
`;

const START = `# Your vault

Plain Markdown files. Obsidian can open this folder, but is not needed.

| Folder | What goes in |
|---|---|
| 00-Inbox | everything new, until you sort it |
| 10-Projects | one folder for each project: a page about it, and a note for each session of your agents |
| 20-Areas | what has no end, such as health or work |
| 30-Resources | what more than one project needs, and what you want to find again |
| 40-Archive | what is done |
| 50-Journal | daily notes and weekly reviews |
| 60-Maps | overviews; start with Home |
| _Templates | patterns for new notes |

"For all projects.md" is yours: what holds for you in every project. Your agents read it.
Himmel writes only into the folders of projects. To take it out, run in the project: himmelctl vault disconnect. All notes stay.
`;
const about = (name) => `# ${name}

What this project is and what is going on now. Your agents read this page when a session starts.
`;

function makeOnce(file, text) {
  try { fs.writeFileSync(file, text, { flag: 'wx' }); } catch (e) { if (e.code !== 'EEXIST') throw e; }
}

const setting = (file, key) => git('config', '--file', file, '--get', key).stdout.trim();

const projectsOf = (home) => path.join(home, fs.existsSync(path.join(home, '10-Projects')) ? '10-Projects' : 'projects');

function makeStructure(vault) {
  const from = path.join(root, ...TEMPLATE);
  const wanted = (file) => !LEFT_OUT.includes(path.relative(from, file));
  for (const folder of STRUCTURE) fs.cpSync(path.join(from, folder), path.join(vault, folder), { recursive: true, filter: wanted });
  fs.writeFileSync(path.join(vault, '40-Archive', '_index.md'), '# Archive\n\nProjects that are done, and notes you no longer need.\n');
  makeOnce(path.join(vault, 'README.md'), START);
}

function identity(project) {
  const first = git('-C', project, 'rev-list', '--max-parents=0', 'HEAD');
  const common = git('-C', project, 'rev-parse', '--path-format=absolute', '--git-common-dir').stdout.trim();
  return { id: first.stdout.trim().split('\n').pop(), name: path.basename(common.endsWith(`${path.sep}.git`) ? path.dirname(common) : project) };
}

function projectFolder(home, project) {
  const { id, name } = identity(project);
  const held = connectedFolder(project);
  if (held && path.dirname(held) === projectsOf(home) && fs.existsSync(path.join(held, MARKER))) {
    git('config', '--file', path.join(held, MARKER), 'notes.project', id);
    return held;
  }
  for (let n = 1; ; n += 1) {
    const folder = path.join(projectsOf(home), n === 1 ? name : `${name}-${n}`);
    const marker = path.join(folder, MARKER);
    if (!fs.existsSync(folder)) {
      fs.mkdirSync(folder, { recursive: true });
      git('config', '--file', marker, 'notes.project', id);
      makeOnce(path.join(folder, 'About.md'), about(path.basename(folder)));
      return folder;
    }
    if (id && setting(marker, 'notes.project') === id) return folder;
  }
}

function own(folder) {
  fs.mkdirSync(folder, { recursive: true });
  makeOnce(path.join(folder, MARKER), '');
  makeOnce(path.join(folder, 'README.md'), README);
}

function connect(project, p) {
  if (p.clone) {
    fs.mkdirSync(path.dirname(p.vault), { recursive: true });
    if (spawnSync('git', ['clone', '--', p.clone, p.vault], { stdio: 'inherit' }).status !== 0) return { error: `git could not get ${p.clone}. The project is not connected` };
    const late = p.team ? ownFolder(p.vault, path.basename(p.folder)) : {};
    const picked = readFolders(p.vault, p.read);
    if (late.error || picked.error) return { error: late.error || picked.error };
  }
  let folder = p.vault;
  let file = null;
  if (p.state !== 'template') {
    if (p.structure) makeStructure(p.vault);
    own(p.home);
    if (projectsOf(p.home).endsWith('projects')) fs.mkdirSync(path.join(p.home, 'shared'), { recursive: true });
    makeOnce(path.join(p.home, 'For all projects.md'), PERSONAL);
    const mine = projectFolder(p.home, project);
    folder = mine;
    if (p.team) {
      own(p.folder);
      folder = projectFolder(p.folder, project);
    }
    file = path.join(mine, MARKER);
    if (!dropFromSearch(file)) return { error: 'the local search could not be changed' };
    for (const [key, value] of [['from.folder', folder], ['from.home', p.home], ['from.vault', p.vault], ['from.pull', String(p.pull)], ['from.weekly', String(p.weekly)], ...p.read.map((r) => ['from.read', r]), ...p.also.map((a) => ['from.also', a])]) {
      if (git('config', '--file', file, '--add', key, value).status !== 0) return { error: `${file} could not be written` };
    }
  }
  const settings = projectSettings(project);
  const wired = script('wire-luna-vault.sh', [settings, folder])
    && script('wire-pretooluse-hooks.sh', ['--sessionstart', settings, root, NOTES_HOOK])
    && (p.sessions ? script('wire-pretooluse-hooks.sh', ['--sessionend', settings, root]) : script('unwire-pretooluse-hooks.sh', ['--sessionend', settings]));
  return wired ? { folder, settings: file } : { error: `the project ${project} could not be connected` };
}

function connectedFolder(project) {
  let folder;
  try { folder = JSON.parse(fs.readFileSync(projectSettings(project), 'utf8')).env.LUNA_VAULT_PATH; } catch { return null; }
  return typeof folder === 'string' ? folder : null;
}

function connection(project) {
  const folder = connectedFolder(project);
  if (!folder) return null;
  const hooks = JSON.parse(fs.readFileSync(projectSettings(project), 'utf8')).hooks || {};
  const sessions = JSON.stringify(hooks.SessionEnd || []).includes('end-session-wiki.sh');
  const from = settingsOf(folder);
  if (!from) return { vault: folder, folder, read: [], also: [], team: false, pull: false, sessions, weekly: false, search: false };
  const all = (key) => git('config', '--file', from, '--get-all', key).stdout.split('\n').filter(Boolean);
  return {
    vault: setting(from, 'from.vault'),
    folder,
    read: all('from.read'),
    also: all('from.also'),
    team: !folder.startsWith(setting(from, 'from.home') + path.sep),
    pull: setting(from, 'from.pull') === 'true',
    sessions,
    weekly: setting(from, 'from.weekly') === 'true',
    search: all('from.search').length > 0,
    ...(hasRemote(folder) && !ownRecord(folder) ? { borrowed: true } : {}),
  };
}

function projectsIn(home, id, held) {
  const at = projectsOf(home);
  if (!isDir(at)) return [];
  const mine = (d) => path.join(at, d) === held || (id && setting(path.join(at, d, MARKER), 'notes.project') === id);
  return fs.readdirSync(at).filter((d) => fs.existsSync(path.join(at, d, MARKER)) && !mine(d));
}

function survey(project, extra) {
  const at = extra && path.resolve(extra);
  if (at && !isDir(at)) return { error: `there is no folder ${at}` };
  const { id, name } = identity(project);
  const connected = connection(project);
  const notes = notesBase();
  const used = isDir(notes) && fs.readdirSync(notes).length > 0;
  const known = knownVaults();
  const paths = new Set([...(known || []).map((v) => v.path), used && notes, connected && connected.vault, at].filter(Boolean));
  const vaults = [...paths].filter(isDir).map((vault) => {
    const is = { name: path.basename(vault), path: vault };
    if (isStampedLunaVault(vault)) return { ...is, template: true, shared: false, home: vault, made: false, taken: false, projects: [] };
    const shared = hasRemote(vault);
    const pulls = shared && isTop(vault);
    const base = shared || vault === notes ? notes : vault;
    const held = connected && connected.vault === vault && settingsOf(connected.folder);
    const home = held ? setting(held, 'from.home') : fs.existsSync(path.join(base, MARKER)) ? base : path.join(base, FOLDER);
    const taken = home !== base && ownFolder(base, path.basename(home)).state === 'taken';
    return { ...is, template: false, shared, pulls, home, made: projectsOf(home).endsWith('10-Projects'), taken, projects: projectsIn(home, id, connected && connected.folder) };
  });
  return { project: name, connected, ...(known ? {} : { unread: true }), vaults: vaults.sort((a, b) => Boolean(b.projects.length) - Boolean(a.projects.length)) };
}

function preview(project, p, search) {
  const now = connection(project);
  const next = { vault: p.vault, read: p.read, also: p.also || [], team: Boolean(p.team), pull: Boolean(p.pull), sessions: p.sessions, weekly: Boolean(p.weekly), search };
  const changes = Object.keys(next)
    .map((id) => ({ id, from: now ? now[id] : null, to: next[id] }))
    .filter((c) => JSON.stringify(c.from) !== JSON.stringify(c.to) && (now || (c.to !== false && c.to.length !== 0)));
  const adds = p.state === 'template' ? [] : [...new Set([p.clone && p.vault, p.home, p.folder])].filter((f) => f && !fs.existsSync(f));
  return { changes, adds: p.structure ? [p.vault, ...STRUCTURE.map((f) => path.join(p.vault, f))] : adds, shared: p.shared };
}

const script = (name, args) => spawnSync(resolveBash(), [path.join(lib, name), ...args], { stdio: 'inherit' }).status === 0;

function disconnect(project) {
  const folder = connectedFolder(project);
  if (!folder) return { folder: null };
  const from = settingsOf(folder);
  if (from && !dropFromSearch(from)) return { error: 'the folders could not be taken out of the local search' };
  const settings = projectSettings(project);
  if (!script('unwire-pretooluse-hooks.sh', ['--sessionend', settings]) || !script('unwire-pretooluse-hooks.sh', ['--notes', settings]) || !script('unwire-luna-vault.sh', [settings])) {
    return { error: `the project ${project} could not be disconnected` };
  }
  return { folder };
}

function searchName(vault) {
  const slug = path.basename(vault).toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '') || 'notes';
  return `${slug}-${crypto.createHash('sha256').update(vault).digest('hex').slice(0, 6)}`;
}

const searched = (settings) => git('config', '--file', settings, '--get-all', 'from.search').stdout.split('\n').filter(Boolean);

function searchFolders(settings, { folder, vault, also, read }) {
  return [path.join(folder, 'sessions'), ...also.map((a) => path.join(path.dirname(path.dirname(settings)), a)), ...read.map((f) => path.join(vault, f))];
}

function addToSearch(plan, r) {
  const all = searchFolders(r.settings, { ...plan, folder: r.folder });
  if (plan.sessions) fs.mkdirSync(all[0], { recursive: true });
  const folders = plan.sessions ? all : all.slice(1);
  return folders.length > 0 && folders.every((f) => script('notes-search.sh', ['add', r.settings, searchName(f), f])) && script('notes-search.sh', ['refresh', r.settings]);
}

function dropFromSearch(settings) {
  const all = (key) => git('config', '--file', settings, '--get-all', key).stdout.split('\n').filter(Boolean);
  const own = searchFolders(settings, { folder: setting(settings, 'from.folder'), vault: setting(settings, 'from.vault'), also: all('from.also'), read: all('from.read') }).map(searchName);
  const mine = searched(settings).filter((n) => own.includes(n));
  git('config', '--file', settings, '--remove-section', 'from');
  const projects = path.dirname(path.dirname(settings));
  const others = new Set(fs.readdirSync(projects).flatMap((d) => searched(path.join(projects, d, MARKER))));
  return mine.filter((n) => !others.has(n)).every((n) => script('notes-search.sh', ['drop', settings, n]));
}

function ownRecord(folder) {
  const notes = notesBase();
  const layers = isDir(notes) ? fs.readdirSync(notes).filter((d) => !fs.existsSync(path.join(notes, d, '.git'))) : [];
  const homes = [path.join(notes, '10-Projects'), ...layers.map((d) => path.join(notes, d, 'projects'))].filter(isDir);
  return homes.flatMap((h) => fs.readdirSync(h).map((d) => path.join(h, d, MARKER))).find((f) => fs.existsSync(f) && setting(f, 'from.folder') === folder);
}

function settingsOf(folder) {
  const marker = path.join(folder, MARKER);
  return ownRecord(folder) || (setting(marker, 'from.home') && setting(marker, 'from.folder') === folder ? marker : null);
}

function ticketsFolder(project, made) {
  const folder = connectedFolder(project) || made;
  if (!folder || !isDir(folder)) return null;
  const mine = ownRecord(folder) || (hasRemote(folder) ? null : settingsOf(folder));
  if (mine) return path.join(path.dirname(mine), 'tickets');
  if (!isStampedLunaVault(folder)) return null;
  const shared = hasRemote(folder);
  const home = shared ? homeOf({ vault: folder, made: false, shared }, {}) : { folder };
  if (home.error) return null;
  if (shared) own(home.folder);
  return path.join(projectFolder(home.folder, project), 'tickets');
}

module.exports = { isStampedLunaVault, knownVaults, plan, connect, disconnect, connectedFolder, ticketsFolder, connection, survey, preview, searchName, addToSearch };
