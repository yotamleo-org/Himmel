import { example } from "./example.js";
import { logo } from "./logos.js";

const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);
const count = (f) => (f.notes || f.more ? `${f.more ? "more than " : ""}${f.notes.toLocaleString("en")} note${f.notes === 1 && !f.more ? "" : "s"}` : "no notes");
const STRUCTURE = [
  ["00-Inbox", "Everything new, until you sort it"],
  ["10-Projects", "One folder for each project"],
  ["20-Areas", "What has no end, such as health or work"],
  ["30-Resources", "What you want to find again, and what more than one project needs"],
  ["40-Archive", "What is done"],
  ["50-Journal", "Daily notes and weekly reviews"],
  ["60-Maps", "Overviews. Start with Home"],
  ["_Templates", "Patterns for new notes"]];
const SAME = /^(journal|daily)|inbox|templ|clip/i;
const NOTES = "~/Notes", last = (p) => p.split("/").pop();
const join = (list) => list.join(", ").replace(/, ([^,]*)$/, " and $1");

export function lunaChoice(data) {
  const now = data.connected, first = data.vaults[0];
  const none = { address: "", dir: "", name: "", was: "", on: false, read: [], also: [], sessions: true, team: false, pull: Boolean(first?.shared), weekly: false, search: false, pick: null, error: "" };
  return now ? { ...none, ...now, place: now.vault } : { ...none, place: first ? first.path : "new" };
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
  const { short, found, ready, vault, made, home, name } = placeOf(data, c);
  const shared = c.place === "address" || Boolean(found?.shared), folder = made ? "10-Projects" : "projects";
  const held = Boolean(data.connected && found && data.connected.vault === found.path), projects = found?.projects ?? [];
  const folders = (found?.folders ?? []).filter((f) => short(f.path) !== home && !(made && ["10-Projects", "30-Resources"].includes(f.name)));
  const own = found?.template ? vault : shared && c.team ? `${vault}/Himmel/projects/${data.project}` : `${home}/${folder}/${data.project}`;
  return { ready, short, vault, home, name, made, shared, folder, held, projects, folders, own, template: Boolean(found?.template), taken: Boolean(found?.taken), known: held || projects.length > 0 };
}

export function lunaArgs(data, c) {
  const w = where(data, c), source = c.place === "new" ? {} : { vault: c.place === "address" ? c.address.trim() : c.place };
  if (w.template) return { ...source, sessions: c.sessions };
  return { ...source, ...(w.name ? { name: w.name } : {}), read: c.read, also: c.also, sessions: c.sessions, team: w.shared && c.team, pull: w.shared && c.pull, weekly: c.weekly, search: c.search };
}

export function lunaChanges(data, c) {
  const now = data.connected, w = where(data, c);
  if (c.place === "none") return now ? [["Vault", w.short(now.vault), "none"]] : [];
  if (!w.ready) return [];
  const list = (v) => (v.length ? v.join(", ") : "none"), flag = (v) => (v ? "on" : "off");
  const rows = [
    ["Vault", now ? w.short(now.vault) : "none", c.place === "new" ? `${NOTES}, new` : w.vault],
    ["Folders agents may read", list(now?.read ?? []), list(c.read)],
    ["Other projects they may read", list(now?.also ?? []), list(c.also)],
    ["Session notes", flag(now?.sessions), flag(c.sessions)],
    ["Session notes for the team", flag(now?.team), flag(w.shared && c.team)],
    ["Git pull when a session starts", flag(now?.pull), flag(w.shared && c.pull)],
    ["Weekly check", flag(now?.weekly), flag(c.weekly)],
    ["Search on this computer", flag(now?.search), flag(c.search)]];
  return rows.filter(([what, from, to]) => from !== to && (!w.template || what === "Vault" || what === "Session notes"));
}

export function lunaGroup(data, c, status = {}) {
  const w = where(data, c), now = data.connected, changes = lunaChanges(data, c);
  const opt = (key, value, on, title, help, { tag = "", soon = false, type = "radio" } = {}) => `<label class="opt${soon ? " no-go" : ""}"><input type="${type}" name="luna-${key}" value="${esc(value)}"${on ? " checked" : ""}${soon ? " disabled" : ""}><span><b>${title}</b>${soon ? "<em>Coming soon</em>" : tag ? `<em>${tag}</em>` : ""}${help ? `<small>${help}</small>` : ""}</span></label>`;
  const ask = (title, body, help = "") => `<section class="q"><h3>${title}</h3>${help ? `<p>${help}</p>` : ""}${body}</section>`;
  const facts = (rows) => `<dl class="facts">${rows.map(([k, v]) => `<dt>${k}</dt><dd>${v}</dd>`).join("")}</dl>`;
  const know = (rows) => `<dl class="know">${rows.map(([k, v]) => `<div><dt>${k}</dt><dd>${v}</dd></div>`).join("")}</dl>`;
  const tree = (lines) => `<div class="term"><pre>${lines.map(([t, fresh, note]) => (fresh ? `<span class="new">${esc(t)}</span>` : esc(t)) + (note ? `   ${esc(note)}` : "")).join("\n")}</pre></div>`;
  const button = (id, text, main, off) => `<button class="w21-btn${main ? " pri" : ""}" type="button" data-luna="${id}"${off ? " disabled" : ""}>${text}</button>`;
  const part = (state, body, go) => `<div class="save" data-state="${state}"${state === "saving" ? ' aria-busy="true"' : ""}>${body}<div class="go">${go}</div></div>`;
  const start = () => {
    const what = { new: "Make the vault and switch Luna on", address: "Get the vault and switch Luna on", folder: "Connect the folder and switch Luna on" }[c.place] ?? `Connect ${esc(last(c.place))} and switch Luna on`;
    return part("changed", w.ready ? `<details><summary><b>Nothing is made before you click.</b> What the click does</summary><ul>${list()}</ul></details>` : "", button("save", what, true, !w.ready) + (w.ready ? "" : `<p role="status">${c.place === "address" ? "Write the address first." : "Choose the folder first."}</p>`));
  };
  const list = () => changes.map(([n, from, to]) => `<li><span>${n}</span><div><s>${esc(from)}</s> → ${esc(to)}</div></li>`).join("") + (w.known || w.template ? "" : `<li><span>New folder</span><div>${esc(w.home)}</div></li>`);
  const save = () => {
    if (status.state === "saving") return part("saving", `<p role="status"><b>Saving…</b> ${esc(status.text ?? "")}</p>`, button("save", "Saving…", true, true));
    if (status.state === "failed") return part("failed", `<p role="status"><b>${now ? "Not everything was saved." : "Nothing was saved."}</b> ${esc(status.text)}</p>`, button("save", "Save again", true) + button("discard", "Discard"));
    if (!now && status.state === "saved") return part("saved", `<p role="status"><b>Luna is off for ${esc(data.project)}.</b> All notes stay where they are.</p>`, button("save", "Switch Luna on again", false));
    if (!now) return start();
    if (changes.length > 0) return part("changed", `<details><summary><b>${changes.length} change${changes.length > 1 ? "s" : ""}, not saved yet:</b> ${changes.map(([n]) => n).join(", ")}</summary><ul>${list()}</ul></details>`, button("save", "Save", true) + button("discard", "Discard"));
    if (status.state === "saved") return part("saved", `<p role="status"><b>Saved.</b> New sessions in ${esc(data.project)} use it. Sessions that are open now keep the old settings.</p>`, "");
    return part("clean", "", `${button("save", "Save", true, true)}<p role="status">Nothing to save.</p>`);
  };
  const body = (left, eg, rows) => `<div class="set-cols"><div>${left}${save()}</div><aside>${example(...eg)}<h3>What it takes</h3>${facts(rows)}</aside></div>`;
  const off = (why = "It is off. What you picked here is kept for when you switch it on again.") => `<section class="q"><p class="set-off">${why}</p></section>`;
  const inner = (made) => (w.ready && !w.template ? made() : off(w.template ? "Nothing to set here. This vault was made with Himmel’s template and keeps its own layout." : "This works once the project has a vault."));
  const changed = (...names) => names.some((n) => changes.some(([name]) => name.startsWith(n)));
  const state = (on, ...names) => (!now || c.place === "none" ? "vault" : changed(...names) ? "unsaved" : on ? "on" : "off");

  const wrong = c.error ? `<p role="alert">${esc(c.error)}</p>` : "";
  const chooser = () => {
    const p = c.pick;
    return `<div class="fld"><label for="luna-dir">Folder</label><div class="path"><input id="luna-dir" value="${esc(c.dir)}" spellcheck="false">${button("pick", "Choose folder")}</div>${wrong}${p ? `<div class="dirs"><header>${esc(w.short(p.at))}${p.up ? `<button class="w21-btn" type="button" data-luna-at="${esc(p.up)}">Up</button>` : ""}<button class="w21-btn" type="button" data-luna-dir="${esc(p.at)}">Take this folder</button></header><ul>${p.folders.map((f) => `<li><button type="button" data-luna-at="${esc(f.path)}">${esc(f.name)}<span>${count(f)}</span></button></li>`).join("") || "<li>No folders in here.</li>"}</ul></div>` : ""}</div>`;
  };
  const address = () => `<div class="fld"><label for="luna-address">Address</label><input id="luna-address" value="${esc(c.address)}" placeholder="github.com/our-team/notes" spellcheck="false">Himmel puts it in ~/Notes, with your own git sign-in. If git may not read it, nothing is made.</div>`;
  const places = () => data.vaults.map((v, i) => opt("place", v.path, c.place === v.path, esc(v.name), `${esc(w.short(v.path))}, ${count(v)}${v.shared ? ". A git repository with a remote, so others read it too." : ""}`, { tag: !now && i === 0 ? "suggested" : "" })).join("")
    + (data.vaults.some((v) => w.short(v.path) === NOTES) ? "" : opt("place", "new", c.place === "new", "Make a vault", "A new folder, ~/Notes, with a structure for several projects.", { tag: !now && !data.vaults.length ? "suggested" : "" }))
    + opt("place", "folder", c.place === "folder", data.vaults.length ? "Another folder" : "A folder on this computer", "An Obsidian vault or any folder with Markdown files.") + (c.place === "folder" ? chooser() : "")
    + opt("place", "address", c.place === "address", `${logo("GitHub")}GitHub repository, not on this computer yet`, "") + (c.place === "address" ? address() : "");
  const inside = () => c.place === "new"
    ? ask("What is in it", know(STRUCTURE.map(([a, b]) => [a, b])), "You can rename and add folders as you like. Obsidian can open it, but is not needed.")
    : (w.taken ? ask("What should Himmel’s folder be called?", `<div class="fld"><input id="luna-name" value="${esc(w.name)}" spellcheck="false"></div>`, "Your vault already has a folder “Himmel” of your own. It stays as it is.") : "")
      + (!w.template && w.folders.length ? ask("Which folders may your agents read?", w.folders.map((f) => opt("read", f.name, c.read.includes(f.name), esc(f.name), "", { tag: count(f), type: "checkbox" })).join(""), "They look there when a question calls for it, and change a note only when you ask for it.") : "");
  const same = w.made ? [] : w.folders.map((f) => f.name).filter((n) => SAME.test(n));

  const mine = esc(data.project), first = w.projects[0], other = esc(first ?? (data.project === "website" ? "game" : "website")), common = w.made ? "30-Resources" : "shared";
  const projects = () => ask("Two projects in one vault", tree([[`${w.home}/`], ["  For all projects.md", !w.known, "yours: what holds everywhere"], [`  ${w.folder}/`, !w.known],
    [`    ${data.project}/`, !w.held], ["      About.md", !w.held, "what it is, what is going on"], ["      sessions/", !w.held, "one note for each session"], [`    ${first ?? other}/`], ["      About.md"], ["      sessions/"], [`  ${common}/`, !w.known, "what more than one project needs"]]),
  first ? "Each project has its own folder." : `${mine} is yours, ${other} is an example. Each project you connect gets its own folder.`)
    + ask(`What an agent in ${mine} reads`, know([["Always", `${mine}/, “For all projects.md” and ${common}/`], [`The notes of ${other}`, c.also.includes(first) ? "Yes, you allowed it" : "No, unless you allow it"]])
      + w.projects.map((p) => opt("also", p, c.also.includes(p), `Also read the notes of ${esc(p)}`, "For projects that belong together.", { type: "checkbox" })).join(""));

  const undo = (what) => ["To undo it", `Switch it off. ${what}`];
  const flip = (on) => (on ? "on" : "off");
  const vaultItem = () => (
    { id: "luna", sign: logo("Luna"), name: "Vault", power: flip(now ? c.place !== "none" : c.on), state: now ? (changed("Vault", "Folders") ? "unsaved" : "on") : c.on ? "unsaved" : "off", now: !now ? (data.vaults.length ? "Not connected" : "No vault yet") : w.ready ? esc(w.vault) : c.place === "none" ? "No vault" : "Not picked yet", lead: "Your agents forget a session when it ends. With Luna, their second brain, the next one can look up what was done and why.",
      body: body(c.place === "none" ? off() : ask("Where is your vault?", places()) + inside(),
        [[["You, in a new session", "Can we use the physics engine for the jump?", "me"], ["Your agent, after reading the note of 3 December", "You tried that a month ago. The player slid off moving platforms, so you went back to computing it by hand."]], `When a session ends, Himmel writes a note into your vault${w.ready ? `, here ${w.own}/sessions/` : ""}. The next session can look there and knows what you tried.`],
        [["Himmel writes", w.ready ? `Only in ${esc(w.template ? `${w.vault}/sessions` : w.shared && c.team ? `${w.home} and ${w.vault}/Himmel` : w.made && w.known ? `${w.home}/${w.folder}` : w.home)}` : "Nothing"], ...(same.length ? [["Stays yours", `${esc(join(same))}. Himmel puts nothing in there.`]] : []), ["Leaves this computer", "Only what your agent opens, to its provider"], undo("All notes stay.")]) });
  const projectsItem = () => (
    { id: "luna-projects", sign: logo("Luna"), name: "Projects", state: state(w.held, "Vault", "Other projects"), now: w.projects.length ? `${mine} and ${w.projects.length} more` : mine, lead: "One vault holds all your projects. What belongs to one lies in its folder, what belongs to you lies there once.",
      body: inner(() => body(projects(),
        [[["You, in the project website", "What is new in the game?", "me"], ["Your agent, after reading the notes of game", "Two levels and a level editor. Shall I put both on the download page?"]], "An agent reads the notes of its own project. Those of another one only if you allow it here."],
        [["Leaves this computer", "Only what your agent opens, to its provider"], ["Cost", "None"], ["To undo it", "Untick the other project. All notes stay."]])) });
  const sessionsItem = () => (
    { id: "luna-sessions", sign: logo("Claude Code"), name: "Session notes", ...(w.ready ? { power: flip(c.sessions) } : {}), state: state(w.ready && c.sessions, "Session notes"), now: w.ready && c.sessions ? "Written when a session ends" : "Not written", lead: "What was done, which files and commits, which commands.",
      body: w.ready ? body(!c.sessions ? off() : ask("How it works", know([["In T3 Code", "After each session, whichever agent did the work"], ["Outside of T3 Code", "When a session of Claude Code ends"], ["Where", `${esc(w.own)}/sessions/`], ["Passwords and keys", "Taken out first. If that check cannot run, no note is saved."]]))
        + (w.shared ? ask("Who may read them?", opt("team", "off", !c.team, "Only you", `They stay on this computer, in ${esc(w.home)}.`, { tag: "default" }) + opt("team", "on", c.team, "The team", "They go into the shared vault. Everybody who has it reads them once they are pushed."), "They hold the commands you ran.") : ""),
        [[["You, in a session", "Fix the double jump.", "me"], ["The note Himmel writes at the end", "Fix the double jump. Changed: player.ts, player.test.ts. Commit: “fix: one jump per key press”. Ran: npm test."]], "The note lies in the folder of this project. The next session finds it there."],
        [["Leaves this computer", "Nothing"], ["Cost", "None, no model is used"], undo("Notes that are there stay.")]) : inner() });
  const searchItem = () => (
    { id: "luna-search", sign: logo("Luna"), name: "Search", state: state(w.ready, "Vault", "Search"), now: c.search ? "On this computer, by meaning" : "The agent looks it up itself", lead: "How your agents find something in the vault.",
      body: inner(() => body(ask("How do they search?", opt("search", "off", !c.search, "The agent looks it up itself", "It searches for words and opens the notes that fit.", { tag: "default" }) + opt("search", "on", c.search, "A search on this computer", "Finds notes by meaning, also when they use other words. Downloads about 3 GB."))
        + ask("Models", know([["Reads the notes in", "Embedding Gemma, on this computer"]]) + opt("model", "provider", false, `${logo("OpenRouter")}OpenRouter, OpenAI or Google`, "Larger models. Your notes would be sent to the provider you pick.", { soon: true })),
        c.search ? [[["You ask your agent", "When do players lose their progress?", "me"], ["Your agent, after the search", "When the game closes while it writes the file. See the note “Crash on level 4”."]], "The note says neither “lose” nor “progress”. The search finds it by its meaning."]
          : [[["You ask your agent", "What did we decide about save files?", "me"], ["Your agent, after looking for “save file”", "One file for each slot, written when a level ends. See the note of 9 December."]], "Your agent searches the notes for words, like it searches your code."],
        c.search ? [["Good for", "Hundreds of notes or more"], ["Download", "About 3 GB, once"], ["Memory", "About 3 GB while it searches"], ["Kept up to date", "When a session starts"], ["Leaves this computer", "Only the passages it finds, to your agent’s provider"], ["Cost", "None per search"]]
          : [["Good for", "Notes you know the words of"], ["Download", "None"], ["Leaves this computer", "Only what the agent opens, to its provider"], ["Cost", "Tokens of your agent, more for broad questions"]])) });
  const teamItem = () => (
    { id: "luna-team", sign: logo("GitHub"), name: "Team notes", power: flip(c.pull), state: state(c.pull, "Git pull"), now: c.pull ? "When a session starts" : "You run git pull yourself", lead: "This vault is a git repository that others use too.",
      body: body(c.pull ? ask("How it works", know([["When", "A session starts"], ["How", "A git pull, only if it needs no merge"], ["If it needs a merge", "Himmel changes nothing and says so"], ["Commits and pushes", "Himmel does neither by itself"]])) : off("It is off. You run git pull yourself."),
        [[["Priya, in the evening", "I added “restart the queue first” to Runbooks/Outage.md and pushed it.", "me"], ["Jonas’ agent, the next morning", "The runbook now says to restart the queue first. Shall I?"]], "When a session starts, Himmel gets the notes the others have pushed."],
        [["Leaves this computer", "Nothing, it only fetches"], ["Cost", "None"], undo("Notes that are there stay.")]) });
  const checkItem = () => (
    { id: "luna-check", sign: logo("Luna"), name: "Weekly check", ...(w.ready && !w.template ? { power: flip(c.weekly) } : {}), state: state(w.ready && c.weekly, "Weekly"), now: c.weekly ? "Once a week" : "No report", lead: "Finds links that lead nowhere and notes nothing links to.",
      body: inner(() => body(c.weekly ? ask("How it works", know([["When", "A session starts and the last check is a week old"], ["Writes", "One report, in a file of its own"], ["Repairs", "Nothing. You or your agent do that."]])) : off("It is off. No report is written."),
        [[["The report says", "Home links to “Level ideas”, and that note is gone. Nothing links to “Old prices”."], ["You ask your agent", "Repair what is in the report.", "me"]], "Once a week Himmel looks through the vault and writes a report. It changes no note."],
        [["Leaves this computer", "Nothing"], ["Cost", "None, no model is used"], undo("Reports that are there stay.")])) });
  const moreItem = () => (
    { id: "luna-more", sign: logo("Luna"), name: "More jobs", state: "soon", now: "Compounding, clips, sync, daily note", lead: "Not there yet. Nothing to set for now.",
      body: know([["Compounding", "Turns what your agents learned into notes you can keep."], ["Daily clips", "Summarises saved pages and finds themes."], ["Save and sync", "Commits and pushes the vault by itself."], ["Your daily note", "Himmel adds its lines to the note you keep for the day."]]) });
  return { name: "Luna", items: [vaultItem(), projectsItem(), sessionsItem(), searchItem(), ...(w.shared ? [teamItem()] : []), checkItem(), moreItem()] };
}

export const unread = (why) => ({ name: "Luna", items: [{ id: "luna", sign: logo("Luna"), name: "Vault", state: "off", now: "Could not be read", lead: esc(why), body: "" }] });

const SWITCH = { "luna-sessions": "sessions", "luna-team": "pull", "luna-check": "weekly" };

export function lunaPower(data, c, id, on) {
  if (SWITCH[id]) return { ...c, [SWITCH[id]]: on };
  if (id !== "luna") return null;
  if (!data.connected) return { ...c, on };
  if (on === (c.place !== "none")) return null;
  return on ? { ...c, place: c.was || data.vaults[0]?.path || "new", was: "" } : { ...c, place: "none", was: c.place };
}

export function lunaInput(input, c) {
  const key = /^luna-/.test(input.name || input.id) ? (input.name || input.id).slice(5) : null;
  if (!key) return null;
  if (key === "read" || key === "also") return { ...c, [key]: input.checked ? [...c[key], input.value] : c[key].filter((v) => v !== input.value) };
  if (key === "place") return { ...c, place: input.value, read: [], also: [], pick: null, name: "", error: "", pull: true, team: false };
  return { ...c, [key]: ["dir", "address", "name"].includes(key) ? input.value : input.value === "on" };
}
