// luna.js: what the Luna pages say and which choices they offer. data: the answer of /api/vault; c: what is picked and not saved yet.
import { esc } from "./render.js";
import { logo } from "./logos.js";
import { side } from "./settings-faces.js";
import { FOLDER } from "./settings-page.js";

const count = (f) => (f.notes || f.more ? `${f.more ? "more than " : ""}${f.notes.toLocaleString("en")} note${f.notes === 1 && !f.more ? "" : "s"}` : "no notes");
const STRUCTURE = {
  "00-Inbox": "Everything new, until you sort it",
  "10-Projects": "One folder for each project",
  "20-Areas": "What has no end, such as health or work",
  "30-Resources": "What you want to find again, and what more than one project needs",
  "40-Archive": "What is done",
  "50-Journal": "Daily notes and weekly reviews",
  "60-Maps": "Overviews. Start with Home",
  "_Templates": "Patterns for new notes",
};
const SAME = /^(journal|daily)|inbox|templ|clip/i;
const NOTES = "~/Notes", last = (p) => p.split("/").pop();
const join = (list) => list.join(", ").replace(/, ([^,]*)$/, " and $1");

export function lunaChoice(data) {
  const now = data.connected, first = data.vaults[0];
  const none = { address: "", dir: "", name: "", was: "", on: false, read: [], also: [], sessions: true, team: false, pull: Boolean(first?.pulls), weekly: false, search: false, pick: null, error: "" };
  return now ? { ...none, ...now, on: true, place: now.vault } : { ...none, place: first ? first.path : "new" };
}

function placeOf(data, c) {
  const short = (p) => (data.home && `${p}/`.startsWith(`${data.home}/`) ? `~${p.slice(data.home.length)}` : p);
  const found = data.vaults.find((v) => v.path === c.place), notes = data.vaults.find((v) => short(v.path) === NOTES);
  const ready = c.place === "new" || Boolean(found) || (c.place === "address" && c.address.trim() !== "");
  const vault = found ? short(found.path) : c.place === "new" ? NOTES : `${NOTES}/${last(c.address.trim().replace(/\/+$|\.git$/g, ""))}`;
  const made = c.place === "new" || Boolean(found ? found.made : notes?.made);
  let home = found ? short(found.home) : made ? NOTES : `${NOTES}/Himmel`, name = "";
  if (found?.taken) { name = c.name.trim() || "Himmel notes"; home = `${home.slice(0, home.lastIndexOf("/"))}/${name}`; }
  else if (home !== vault && home !== NOTES && last(home) !== "Himmel") name = last(home);
  return { short, found, ready, vault, made, home, name };
}

function where(data, c) {
  const at = placeOf(data, c), { short, found, vault, made, home } = at;
  const shared = c.place === "address" || Boolean(found?.shared), pulls = c.place === "address" || Boolean(found?.pulls), folder = made ? "10-Projects" : "projects";
  const held = Boolean(data.connected && found && data.connected.vault === found.path), projects = found?.projects ?? [];
  const folders = (found?.folders ?? []).filter((f) => short(f.path) !== home && !(made && ["10-Projects", "30-Resources"].includes(f.name)));
  const own = found?.template ? vault : shared && c.team ? `${vault}/Himmel/projects/${data.project}` : `${home}/${folder}/${data.project}`;
  return { ...at, shared, pulls, folder, held, projects, folders, own, template: Boolean(found?.template), taken: Boolean(found?.taken), known: held || projects.length > 0 };
}

export function lunaArgs(data, c) {
  const w = where(data, c), source = c.place === "new" ? {} : { vault: c.place === "address" ? c.address.trim() : c.place };
  if (w.template) return { ...source, sessions: c.sessions };
  return { ...source, ...(w.name ? { name: w.name } : {}), read: c.read, also: c.also, sessions: c.sessions, team: w.shared && c.team, pull: w.pulls && c.pull, weekly: c.weekly, search: c.search };
}

export function lunaChanges(data, c) {
  const now = data.connected, w = where(data, c);
  if (!c.on) return now ? [["Vault", w.short(now.vault), "Off"]] : [];
  if (!w.ready) return [];
  const list = (v) => (v.length ? v.join(", ") : "none"), flag = (v) => (v ? "on" : "off");
  const rows = [
    ...(c.again && w.short(now.vault) === w.vault ? [["Settings", "From the vault", "Yours"]] : []),
    ["Vault", now ? w.short(now.vault) : "Off", c.place === "new" ? `${NOTES}, new` : w.vault],
    ["Folders agents may read", list(now?.read ?? []), list(c.read)],
    ["Other projects they may read", list(now?.also ?? []), list(c.also)],
    ["Session notes", flag(now?.sessions), flag(c.sessions)],
    ["Session notes for the team", flag(now?.team), flag(w.shared && c.team)],
    ["Git pull when a session starts", flag(now?.pull), flag(w.pulls && c.pull)],
    ["Weekly check", flag(now?.weekly), flag(c.weekly)],
    ["Search on this computer", flag(now?.search), flag(c.search)]];
  return rows.filter(([what, from, to]) => from !== to && (!w.template || what === "Vault" || what === "Session notes"));
}

/** Everything that waits for one project, as one line of the Save box. */
export function lunaWaits(data, c) {
  const rows = lunaChanges(data, c);
  if (!rows.length) return null;
  const w = where(data, c), [what, from, to] = rows[0], vault = what === "Vault";
  const rest = (vault ? rows.slice(1) : rows).map(([name, , value]) => `${name}: ${value}.`);
  const fresh = !c.on ? ["All notes stay where they are."] : vault && !w.known && !w.template ? [`New folder: ${w.home}.`] : [];
  return { item: "Vault", title: "Luna", ...(vault ? { from, to } : { to: rest.join(" ") }), ask: (vault ? [...fresh, ...rest] : []).join(" ") };
}

const ask = (title, inside, help = "") => `<section class="ask"><header><h3>${esc(title)}</h3></header>${help ? `<p>${esc(help)}</p>` : ""}${inside}</section>`;
const facts = (rows) => `<dl class="facts">${Object.entries(rows).map(([k, v]) => `<dt>${esc(k)}</dt><dd>${esc(v)}</dd>`).join("")}</dl>`;
const talk = (...turns) => `<div class="show show-talk">${turns.map(([who, text, me]) => `<p${me ? ' class="me"' : ""}><b>${esc(who)}</b>${esc(text)}</p>`).join("")}</div>`;
const tree = (lines) => `<div class="show show-tree"><pre>${lines.map(([text, fresh, note]) => (fresh ? `<span class="new">${esc(text)}</span>` : esc(text)) + (note ? `   ${esc(note)}` : "")).join("\n")}</pre></div>`;
const opt = (key, value, on, title, help, { tag = "", soon = false, type = "radio", sign = "" } = {}) => `<label class="opt${soon ? " no-go" : ""}"><input class="input" type="${type}" name="luna-${key}" data-luna="${key}" value="${esc(value)}"${on ? " checked" : ""}${soon ? " disabled" : ""}><b>${logo(sign)}${esc(title)}</b>${soon ? "<em>Coming soon</em>" : tag ? `<em>${esc(tag)}</em>` : ""}${help ? `<small>${esc(help)}</small>` : ""}</label>`;
const rows = (label, options, role = "radiogroup") => `<div class="rows" role="${role}" aria-label="${esc(label)}">${options.join("")}</div>`;
const button = (text, act, kind = "outline") => `<button class="btn" data-variant="${kind}" type="button" data-do="${esc(`luna:${act}`)}">${esc(text)}</button>`;
const field = (id, label, value, more = "") => `<div class="field"><label for="luna-${id}">${esc(label)}</label><input class="input" type="text" id="luna-${id}" name="luna-${id}" data-luna="${id}" value="${esc(value)}" spellcheck="false" autocomplete="off">${more}</div>`;
const NO_MODEL = "None, no model is used", TO_PROVIDER = "Only what your agent opens, to its provider", OFF = "Switch it off. Notes that are there stay.";

function chooser(w, c) {
  const p = c.pick;
  const folder = (f) => `<div class="opt thing">${FOLDER}<b>${esc(f.name)}</b>${button("Open", `at=${f.path}`)}<small>${esc(count(f))}</small></div>`;
  const inside = p ? `<div class="dirs"><header><b>${esc(w.short(p.at))}</b>${p.up ? button("Up", `at=${p.up}`) : ""}${button("Take this folder", `take=${p.at}`)}</header>${p.folders.length ? rows("Folders", p.folders.map(folder), "group") : "<p>No folders in here.</p>"}</div>` : "";
  return `${field("dir", "Folder", c.dir, button("Choose folder", "pick"))}${c.error ? `<p class="none" role="alert">${esc(c.error)}</p>` : ""}${inside}`;
}

/** Not connected and not switched on yet: the choices are open all the same. */
const invites = (data, c) => !data.connected && !c.on;

function vaultMain(data, c, w) {
  const notes = data.vaults.some((v) => w.short(v.path) === NOTES), fresh = !data.connected;
  const places = [
    ...data.vaults.map((v, i) => opt("place", v.path, c.place === v.path, v.name, `${w.short(v.path)}, ${count(v)}${v.shared ? ". A git repository with a remote, so others read it too." : ""}`, { tag: fresh && i === 0 ? "suggested" : "" })),
    ...(notes ? [] : [opt("place", "new", c.place === "new", "Make a vault", "A new folder, ~/Notes, with a structure for several projects.", { tag: fresh && !data.vaults.length ? "suggested" : "" })]),
    opt("place", "folder", c.place === "folder", data.vaults.length ? "Another folder" : "A folder on this computer", "An Obsidian vault or any folder with Markdown files."),
    opt("place", "address", c.place === "address", "GitHub repository, not on this computer yet", "Himmel puts it in ~/Notes, with your own git sign-in. If git may not read it, nothing is made.", { sign: "GitHub" })];
  const more = c.place === "folder" ? chooser(w, c) : c.place === "address" ? field("address", "Address, like github.com/our-team/notes", c.address) : "";
  const lent = data.connected?.borrowed && !c.again ? `<section class="ask"><p class="none" role="status">These settings come from the vault, your own record is missing. Connect again to make them yours.</p>${button("Connect again", "again")}</section>` : "";
  const unread = data.unread ? `<p class="none" role="status">Obsidian's list of vaults could not be read, so some may be missing here. Choose the folder yourself.</p>` : "";
  return lent + ask("Where is your vault?", unread + rows("Where is your vault?", places) + more) + (invites(data, c) ? ask("Ready?", `<p>${button("Switch Luna on", "on", "primary")}</p>`, "Nothing is made or changed before you click Save.") : "") + vaultInside(c, w);
}

function vaultInside(c, w) {
  if (c.place === "new") return ask("What is in it", facts(STRUCTURE), "You can rename and add folders as you like. Obsidian can open it, but is not needed.");
  const name = w.taken ? ask("What should Himmel’s folder be called?", field("name", "Name", w.name), "Your vault already has a folder “Himmel” of your own. It stays as it is.") : "";
  const read = w.folders.map((f) => opt("read", f.name, c.read.includes(f.name), f.name, "", { tag: count(f), type: "checkbox" }));
  return name + (!w.template && read.length ? ask("Which folders may your agents read?", rows("Folders", read, "group"), "They look there when a question calls for it, and change a note only when you ask for it.") : "");
}

function vaultSide(data, c, w) {
  const same = w.made ? [] : w.folders.map((f) => f.name).filter((n) => SAME.test(n));
  const writes = !w.ready ? "Nothing" : `Only in ${w.template ? `${w.vault}/sessions` : w.shared && c.team ? `${w.home} and ${w.vault}/Himmel` : w.made && w.known && !c.weekly ? `${w.home}/${w.folder}` : w.home}`;
  return side(talk(["You, in a new session", "Can we use the physics engine for the jump?", "me"], ["Your agent, after reading the note of 3 December", "You tried that a month ago. The player slid off moving platforms, so you went back to computing it by hand."]),
    `After a session, Himmel writes a note into your vault${w.ready ? `, here ${w.own}/sessions/` : ""}. The next session can look there and knows what you tried.`,
    { "Himmel writes": writes, ...(same.length ? { "Stays yours": `${join(same)}. Himmel puts nothing in there.` } : {}), "Leaves this computer": TO_PROVIDER, "To undo it": "Switch it off. All notes stay." });
}

function projectsMain(data, c, w) {
  const mine = data.project, first = w.projects[0], other = first ?? (mine === "website" ? "game" : "website"), common = w.made ? "30-Resources" : "shared";
  const also = w.projects.map((p) => opt("also", p, c.also.includes(p), `Also read the notes of ${p}`, "For projects that belong together.", { type: "checkbox" }));
  return ask("Two projects in one vault", tree([[`${w.home}/`], ["  For all projects.md", !w.known, "holds everywhere"], [`  ${w.folder}/`, !w.known],
    [`    ${mine}/`, !w.held], ["      About.md", !w.held, "what it is, what is new"], ["      sessions/", !w.held, "one note for each session"], [`    ${other}/`], ["      About.md"], ["      sessions/"], [`  ${common}/`, !w.known, "for several projects"]]),
  first ? "Each project has its own folder." : `${mine} is yours, ${other} is an example. Each project you connect gets its own folder.`)
    + ask(`What an agent in ${mine} reads`, facts({ Always: `${mine}/, “For all projects.md” and ${common}/`, [`The notes of ${other}`]: c.also.includes(first) ? "Yes, you allowed it" : "No, unless you allow it" }) + (also.length ? rows("Other projects", also, "group") : ""));
}

const projectsSide = () => side(talk(["You, in the project website", "What is new in the game?", "me"], ["Your agent, after reading the notes of game", "Two levels and a level editor. Shall I put both on the download page?"]),
  "An agent reads the notes of its own project. Those of another one only if you allow it here.", { "Leaves this computer": TO_PROVIDER, Cost: "None", "To undo it": "Untick the other project. All notes stay." });

const sessionsMain = (data, c, w) => ask("How it works", facts({ "In T3 Code": "After each session, whichever agent did the work", "In a terminal": "After each session of Claude Code, Codex, Gemini or Grok Build", Where: `${w.own}/sessions/`, "Passwords and keys": "Taken out first. If that check cannot run, no note is saved." }))
  + (w.shared ? ask("Who may read them?", rows("Who may read them?", [opt("team", "off", !c.team, "Only you", `They stay on this computer, in ${w.home}.`, { tag: "default" }), opt("team", "on", c.team, "The team", "They go into the shared vault. Everybody who has it reads them once they are pushed.")]), "They hold the commands you ran.") : "");
const sessionsSide = () => side(talk(["You, in a session", "Fix the double jump.", "me"], ["The note Himmel writes at the end", "Fix the double jump. Changed: player.ts, player.test.ts. Commit: “fix: one jump per key press”. Ran: npm test."]),
  "The note lies in the folder of this project. The next session finds it there.", { "Leaves this computer": "Nothing", Cost: NO_MODEL, "To undo it": OFF });

const searchMain = (_data, c) => ask("How do they search?", rows("How do they search?", [
  opt("search", "off", !c.search, "The agent looks it up itself", "It searches for words and opens the notes that fit.", { tag: "default" }),
  opt("search", "on", c.search, "A search on this computer", "Finds notes by meaning, also when they use other words. Downloads about 3 GB, a small model named Embedding Gemma."),
  opt("search", "provider", false, "A model of OpenRouter, OpenAI or Google", "Larger models. The text of your notes would leave this computer and go to the provider you pick.", { soon: true, sign: "OpenRouter" })]));
const searchSide = (_data, c) => (c.search ? side(talk(["You ask your agent", "When do players lose their progress?", "me"], ["Your agent, after the search", "When the game closes while it writes the file. See the note “Crash on level 4”."]),
  "The note says neither “lose” nor “progress”. The search finds it by its meaning.",
  { "Good for": "Hundreds of notes or more", Download: "About 3 GB, once", Memory: "About 3 GB while it searches", "Kept up to date": "When a session starts", "Leaves this computer": "Only the passages it finds, to your agent’s provider", Cost: "None per search" })
  : side(talk(["You ask your agent", "What did we decide about save files?", "me"], ["Your agent, after looking for “save file”", "One file for each slot, written when a level ends. See the note of 9 December."]),
    "Your agent searches the notes for words, like it searches your code.",
    { "Good for": "Notes you know the words of", Download: "None", "Leaves this computer": "Only what the agent opens, to its provider", Cost: "Tokens of your agent, more for broad questions" }));

const teamMain = () => ask("How it works", facts({ When: "A session starts", How: "A git pull, only if it needs no merge", "If it needs a merge": "Himmel changes nothing and says so", "Commits and pushes": "Himmel does neither by itself" }));
const teamSide = () => side(talk(["Priya, in the evening", "I added “restart the queue first” to Runbooks/Outage.md and pushed it.", "me"], ["Jonas’ agent, the next morning", "The runbook now says to restart the queue first. Shall I?"]),
  "When a session starts, Himmel gets the notes the others have pushed.", { "Leaves this computer": "Nothing, it only fetches", Cost: "None", "To undo it": OFF });

const checkMain = () => ask("How it works", facts({ When: "A session starts and the last check is a week old", Writes: "One report, in a file of its own", Repairs: "Nothing. You or your agent do that." }));
const checkSide = () => side(talk(["The report says", "Home links to “Level ideas”, and that note is gone. Nothing links to “Old prices”."], ["You ask your agent", "Repair what is in the report.", "me"]),
  "Once a week Himmel looks through the vault and writes a report. It changes no note.", { "Leaves this computer": "Nothing", Cost: NO_MODEL, "To undo it": "Switch it off. Reports that are there stay." });

const SWITCH = { "Session notes": "sessions", "Team notes": "pull", "Weekly check": "weekly" };
const LINES = { Vault: ["Vault", "Folders", "Settings"], Projects: ["Other projects"], "Session notes": ["Session notes"], Search: ["Search"], "Team notes": ["Git pull"], "Weekly check": ["Weekly"] };
const KINDS = {
  Vault: { lead: "Your agents forget a session when it ends. With Luna, their second brain, the next one can look up what was done and why.", main: vaultMain, side: vaultSide,
    now: (data, c, w) => (!c.on ? (data.vaults.length ? "Not connected" : "No vault yet") : w.ready ? w.vault : "Not picked yet") },
  Projects: { lead: "One vault holds all your projects. What belongs to one lies in its folder, what belongs to you lies there once.", main: projectsMain, side: projectsSide,
    now: (data, _c, w) => (w.projects.length ? `${data.project} and ${w.projects.length} more` : data.project) },
  "Session notes": { lead: "What was done, which files and commits, which commands.", main: sessionsMain, side: sessionsSide, now: (_data, c) => (c.sessions ? "Written after a session" : "Not written") },
  Search: { lead: "How your agents find something in the vault.", main: searchMain, side: searchSide, now: (_data, c) => (c.search ? "On this computer, by meaning" : "The agent looks it up itself") },
  "Team notes": { lead: "This vault is a git repository that others use too.", main: teamMain, side: teamSide, now: (_data, c) => (c.pull ? "When a session starts" : "You run git pull yourself") },
  "Weekly check": { lead: "Finds links that lead nowhere and notes nothing links to.", main: checkMain, side: checkSide, now: (_data, c) => (c.weekly ? "Once a week" : "No report") },
};
const SOON = { group: "Luna", name: "More jobs", id: "more-jobs", sign: "Luna", state: "soon", power: null, now: "Compounding, clips, sync, daily note", lead: "Not there yet. Nothing to set for now.", side: "",
  main: ask("What comes", facts({ Compounding: "Turns what your agents learned into notes you can keep.", "Daily clips": "Summarises saved pages and finds themes.", "Save and sync": "Commits and pushes the vault by itself.", "Your daily note": "Himmel adds its lines to the note you keep for the day." })) };
const closed = (why) => `<section class="ask"><p class="none">${esc(why)}</p></section>`;

/** The things of the group Luna for one project. power: true or false where there is a switch, null where there is none; open: the choices stay open while it is off. */
export function lunaItems(data, c) {
  const w = where(data, c), changed = lunaChanges(data, c).map(([what]) => what);
  const item = (name) => {
    const kind = KINDS[name], needs = name !== "Vault" && !(c.on && w.ready), fixed = w.template && !["Vault", "Session notes"].includes(name);
    const power = needs || fixed ? null : name === "Vault" ? c.on : SWITCH[name] ? c[SWITCH[name]] : null;
    const main = needs ? closed("This works once the project has a vault.") : fixed ? closed("Nothing to set here. This vault was made with Himmel’s template and keeps its own layout.") : kind.main(data, c, w);
    const state = changed.some((what) => LINES[name].some((l) => what.startsWith(l))) ? "unsaved" : needs ? "needs" : "";
    return { group: "Luna", name, id: name.toLowerCase().replace(" ", "-"), sign: "Luna", lead: kind.lead, now: kind.now(data, c, w), power, state, main, side: kind.side(data, c, w), open: name === "Vault" && invites(data, c) };
  };
  return [...Object.keys(KINDS).filter((name) => name !== "Team notes" || w.pulls).map(item), SOON];
}

/** The group where no single project is picked: each project has its own vault. */
export const lunaForAll = (projects, address) => [{ group: "Luna", name: "Vault", id: "vault", sign: "Luna", power: null, state: "", now: "For each project", lead: KINDS.Vault.lead,
  main: ask("Which project?", `<div class="rows">${projects.map((p) => `<a class="opt thing" href="${esc(address("vault", p))}">${logo("Luna")}<b>${esc(p)}</b><small>Choose its vault</small><i class="go"></i></a>`).join("")}</div>`, "Each project is connected on its own. Several projects can share one vault."),
  side: side(talk(["You, in the project website", "What is new in the game?", "me"], ["Your agent, after reading the notes of game", "Two levels and a level editor. Shall I put both on the download page?"]), "One vault can hold the notes of all your projects, each in its own folder.", { "Leaves this computer": TO_PROVIDER, Cost: "None" }) }];

export const lunaUnread = (why) => [{ group: "Luna", name: "Vault", id: "vault", sign: "Luna", power: null, state: "", now: "Could not be read", lead: KINDS.Vault.lead, main: closed(why), side: "" }];

export function lunaPower(c, name, on) {
  return name === "Vault" ? { ...c, on } : { ...c, [SWITCH[name]]: on };
}

export function lunaInput({ luna: key, value, checked }, before) {
  const c = { ...before, on: true };
  if (key === "read" || key === "also") return { ...c, [key]: checked ? [...c[key], value] : c[key].filter((v) => v !== value) };
  if (key === "place") return { ...c, place: value, read: [], also: [], pick: null, name: "", error: "", pull: true, team: false };
  return { ...c, [key]: ["dir", "address", "name"].includes(key) ? value : value === "on" };
}
