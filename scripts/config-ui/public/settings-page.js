// settings-page.js: the setup pages (#/config?tile=project). A list on the left, one thing on the right, and one Save for all of it.
// What a page says beyond the settings list (its example, its switch) stands in settings-faces.js.
import { esc } from "./render.js";
import { logo } from "./logos.js";
import { FACES } from "./settings-faces.js";
import { FIRST, findButton, findField, findings, indexed, newFind, placeOf, thingsIn } from "./settings-find.js";
import { AS_ALL, choose, labelOf, putBack, saveChanges, shown, typedForm } from "./settings.js";

const HERE = "#/config?tile=project";
const SIGN = {
  on: '<circle cx="7" cy="7" r="5.5" fill="currentColor"/>',
  off: '<circle cx="7" cy="7" r="4.5" fill="none" stroke="currentColor" stroke-width="2"/>',
};
const WORD = { on: "On", off: "Off", unsaved: "Not saved", own: "Only here", soon: "Coming soon", needs: "Needs a vault" };
const stroke = (path, cls = "") => `<svg${cls && ` class="${cls}"`} viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${path}</svg>`;
const BOXES = stroke('<path d="M3.5 6.5h6l2 2.5h9v10.5h-17z"/>');
export const FOLDER = stroke('<path d="M3.5 6.5h6l2 2.5h9v10.5h-17z"/>', "logo");
const CLOCK = stroke('<path d="M4 12a8 8 0 1 0 2.6-5.9M4 4.5v4h4M12 8v4.3l3 1.7"/>', "logo");
const DIALS = stroke('<path d="M4 7h9M19 7h1M4 17h1M11 17h9"/><circle cx="16" cy="7" r="2.5"/><circle cx="8" cy="17" r="2.5"/>', "logo");
const UPDOWN = stroke('<path d="m8 15 4 4 4-4M8 9l4-4 4 4"/>');
const LOOK = { "": "outline", pri: "primary", away: "destructive", link: "link" };

const sign = (state) => (SIGN[state] ? `<svg class="sg" viewBox="0 0 14 14" aria-hidden="true">${SIGN[state]}</svg>` : "");
const mark = (state) => `<span class="st" data-s="${state}">${sign(state)}${WORD[state]}</span>`;
const button = (title, act, kind = "", off = false) => `<button class="btn ${kind}" data-variant="${LOOK[kind]}" type="button" data-do="${esc(act)}"${off ? " disabled" : ""}>${esc(title)}</button>`;
const count = (n) => `${n} ${n === 1 ? "change" : "changes"}`;
const whose = (c) => (c.person ? `Only for you in ${c.project}` : c.project ? `Only ${c.project}` : "All projects");
const turned = (c) => `<p class="turned">${c.from ? `<span class="was">${esc(c.from)}</span><span aria-label="becomes">→</span>` : ""}<span>${esc(c.to)}</span></p>`;
const section = (title, whom, inside, mine = false, name = "") => `<section class="ask"${name && ` data-name="${esc(name)}"`}><header><h3>${esc(title)}</h3>${whom ? `<em class="whom${mine ? " mine" : ""}">${esc(whom)}</em>` : ""}</header>${inside}</section>`;

export const idOf = (item) => item.toLowerCase().replace(/[^a-z0-9]+/g, "-");
const OTHER = { id: "other", name: "All other settings", group: "", about: "Keys, reviewers, folders", href: "#/config", also: "login sign in password token secret key account code review reviewer critic judge luna telegram clips links" };
const PAST = { id: "history", name: "History", group: "", also: "undo log revert put back" };
const GROUPS = ["Luna", "Links and clips", "Telegram", "Tickets and commits", "Code review"];
export const addressOf = (id, project) => `${HERE}${id ? `&set=${id}` : ""}${project ? `&for=${encodeURIComponent(project)}` : ""}`;
const clock = (time) => new Date(time).toTimeString().slice(0, 5);
function dayOf(time, now) {
  const at = new Date(time), day = (d) => new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime(), ago = Math.round((day(now) - day(at)) / 86_400_000);
  return ago === 0 ? "Today" : ago === 1 ? "Yesterday" : at.toLocaleDateString("en-GB", { day: "numeric", month: "long", ...(at.getFullYear() === now.getFullYear() ? {} : { year: "numeric" }) });
}

export const newUi = () => ({ view: null, section: null, changes: [], parts: [], open: false, state: "", say: "", undo: null, gone: null, leave: null, typed: {} });

/** The things of the list, in the order of their groups: [{group, name, id, rows}]; extra: things that bring their own page (main, side), without rows. A project shows only what it can have for itself, unless it can have nothing. */
function itemsOf(model, extra = []) {
  const able = model.rows.filter((r) => r.perProject), rows = model.project && able.length ? able : model.rows;
  const at = (group) => GROUPS.indexOf(group) >>> 0;
  const items = new Map();
  for (const r of rows) {
    const { section: group, item: name } = r.page;
    if (!items.has(name)) items.set(name, { group, name, id: idOf(name), rows: [] });
    items.get(name).rows.push(r);
  }
  return [...extra, ...items.values()].sort((a, b) => at(a.group) - at(b.group));
}

const titleOf = (item, row) => (item.rows.length === 1 ? item.name : `${item.name}: ${row.page.title.replace(/\?$/, "")}`);

function picker(model) {
  const option = (value, label, more) => `<div role="option" data-value="${esc(value)}" data-label="${esc(label)}"${value === (model.project ?? "") ? ' aria-selected="true"' : ""}><span>${esc(label)}</span>${more ? `<small>${more}</small>` : ""}</div>`;
  const is = model.project ?? "All projects", many = (p) => (model.own[p]?.length ? `${model.own[p].length} different` : "No difference");
  return `<div class="set-for"><div class="select for" id="set-for"><button type="button" id="set-for-t" aria-haspopup="listbox" aria-expanded="false" aria-controls="set-for-l" aria-label="Settings for: ${esc(is)}">${BOXES}<span>${esc(is)}</span>${UPDOWN}</button>
    <div data-popover aria-hidden="true"><div role="listbox" id="set-for-l" aria-orientation="vertical" aria-labelledby="set-for-t">${option("", "All projects")}${model.projects.map((p) => option(p, p, many(p))).join("")}</div></div>
    <input type="hidden" name="set-for" value="${esc(model.project ?? "")}"></div></div>`;
}

function list(model, ui, items, is, last, unfolded, find) {
  const p = model.project, cut = find.cut(), stays = (i) => !cut || find.count(i.id) > 0, here = (id) => (id === is && !find.on ? ' aria-current="true"' : "");
  const many = (id) => `<span class="n" aria-label="${find.count(id)} found">${find.count(id)}</span>`;
  const now = (i) => { const r = i.rows[0], v = shown(r, p, ui.changes).value, o = FACES[i.name]?.now?.(v) ?? labelOf(r, v); return o; };
  const signOf = (i) => { const v = shown(i.rows[0], p, ui.changes).value, o = i.rows[0].page.options?.find((x) => x.value === v); return logo(o?.logo) || logo(FACES[i.name]?.sign) || DIALS; };
  const waits = (i) => ui.changes.some((c) => c.project === p && c.item === i.name);
  const own = (i) => p !== null && i.rows.some((r) => shown(r, p, ui.changes).own);
  const more = (i) => (i.main ? (i.state === "unsaved" ? mark("unsaved") : "") : waits(i) ? mark("unsaved") : own(i) ? mark("own") : "");
  const entry = (i) => {
    if (i.main) return `<li><a href="${esc(addressOf(i.id, p))}"${here(i.id)}>${logo(i.sign)}<b>${esc(i.name)}</b>${cut ? many(i.id) : i.power === null ? "" : mark(i.power ? "on" : "off")}<small>${esc(i.now)}</small>${i.state && !cut ? mark(i.state) : ""}</a></li>`;
    const on = FACES[i.name]?.power && shown(i.rows[0], p, ui.changes).value;
    return `<li><a href="${esc(addressOf(i.id, p))}"${here(i.id)}>${signOf(i)}<b>${esc(i.name)}</b>${cut ? many(i.id) : on ? mark(on === "off" ? "off" : "on") : ""}<small>${esc(now(i))}</small>${cut ? "" : more(i)}</a></li>`;
  };
  const left = items.filter(stays), groups = [...new Set(left.map((i) => i.group))].map((g) => {
    const of = left.filter((i) => i.group === g), open = cut || of.some((i) => i.id === is) || unfolded.includes(g);
    return `<details data-group="${esc(g)}"${open ? " open" : ""}><summary><span>${esc(g)}</span>${of.map(more).find(Boolean) ?? ""}</summary><ul>${of.map(entry).join("")}</ul></details>`;
  }).join("");
  const alone = [[PAST, CLOCK, last, addressOf("history", p)], [OTHER, DIALS, OTHER.about, OTHER.href]].filter(([i]) => stays(i)).map(([i, icon, about, to]) => `<li><a href="${esc(to)}"${here(i.id)}>${icon}<b>${i.name}</b>${cut ? many(i.id) : ""}<small>${esc(about)}</small></a></li>`).join("");
  return `<nav class="set-list" aria-label="Settings">${findField(find)}${picker(model)}${groups}${alone && `<ul class="alone">${alone}</ul>`}</nav>`;
}

function formField(ui, { path, title, help, blocked, broken }, is, fixed, lead) {
  const text = ui.typed[path] ?? ui.changes.find((c) => c.path === path)?.typed ?? is.value ?? "", fault = blocked ?? (broken && `Himmel cannot use this form: ${broken}`);
  return `${help && !lead ? `<p>${esc(help)}</p>` : ""}<textarea data-setting="${esc(path)}" rows="9" aria-label="${esc(title)}" spellcheck="false"${fixed || blocked ? " disabled" : ""}>\n${esc(text)}</textarea>${fault ? `<p>${esc(fault)}</p>` : ""}`;
}

function question(model, ui, item, row, off) {
  const p = model.project, { path, title, help, options } = row.page, face = FACES[item.name] ?? {}, is = shown(row, p, ui.changes), fixed = p !== null && (!row.perProject || is.person);
  const others = p === null ? model.projects.filter((x) => shownOwn(model, ui, x, path)) : [];
  const whom = p === null ? (others.length ? `All projects except ${others.length > 2 ? others.length : others.join(", ")}` : "All projects") : is.own ? whose({ person: is.person, project: p }) : fixed ? "All projects" : AS_ALL;
  if (row.page.input === "lines") return section(title, whom, formField(ui, row.page, is, fixed, face.lead), false, row.name);
  const offered = face.power === path ? options.filter((o) => o.value !== "off") : options;
  const rows = offered.map((o) => `<label class="opt${o.blocked ? " no-go" : ""}"><input class="input" type="radio" name="${esc(path)}" data-setting="${esc(path)}" value="${esc(o.value)}"${o.value === is.value ? " checked" : ""}${o.blocked || fixed || off ? " disabled" : ""}>
    <b>${logo(o.logo)}${esc(o.label)}</b>${o.value === row.page.default ? "<em>default</em>" : ""}<small>${esc([o.help, o.ask, o.blocked].filter(Boolean).join(" "))}</small></label>`).join("");
  const body = offered.length === 1 ? `<p>${esc(offered[0].help)}</p>` : `${help && !face.lead ? `<p>${esc(help)}</p>` : ""}<div class="rows" role="radiogroup" aria-label="${esc(title)}">${rows}</div>`;
  const person = is.person ? "<p>Set for you alone, in <code>.himmel/project.conf.local</code> of this project. Change it there.</p>" : "";
  const same = is.own && !is.person ? button("Same as all projects again", `same:${path}`, "link") : "";
  const different = others.length ? section("Different for a project", "", `<div class="rows">${others.map((x) => `<a class="opt thing" href="${esc(addressOf(item.id, x))}">${FOLDER}<b>${esc(x)}</b><small>Has its own setting</small><i class="go"></i></a>`).join("")}</div>`) : "";
  return section(face.heading ?? title, whom, person + body + same, is.own, row.name) + different;
}

const shownOwn = (model, ui, project, path) => { const c = ui.changes.find((x) => x.project === project && x.path === path); return c ? c.value !== null : Boolean(model.own[project]?.includes(path)); };

function historyPage(model, ui, history) {
  if (!history) return '<div class="set-wide"><p role="status">Loading…</p></div>';
  if (history.error) return `<div class="set-wide"><p class="none" role="alert">${esc(history.error)}</p></div>`;
  const rows = history.rows.filter((r) => model.project === null || r.projectName === model.project);
  if (!rows.length) return '<div class="set-wide"><p class="none">Nothing was changed yet.</p></div>';
  const now = new Date(), days = Map.groupBy ? Map.groupBy(rows, (r) => dayOf(r.time, now)) : rows.reduce((m, r) => { const d = dayOf(r.time, now); return m.set(d, [...(m.get(d) ?? []), r]); }, new Map());
  const say = (r, side) => r[`${side}Label`] ?? r[side] ?? (r.projectName ? AS_ALL : "Himmel's default");
  const change = (r) => (r.secret ? { to: { replaced: "Replaced", removed: "Removed" }[r.secret] ?? "Saved" } : r.tooLong ? { to: "Changed, too long to show" } : { from: String(say(r, "from")), to: String(say(r, "to")) });
  const line = (r) => `<li><time datetime="${esc(r.time)}">${clock(r.time)}</time><div><b>${esc(r.item ?? r.title ?? r.path)}</b><small>${esc(whose({ person: r.layer === "project-local", project: r.projectName }))}</small></div>${turned(change(r))}<small>${r.source === "page" ? "In the browser" : "By command"}</small>${r.canPutBack ? button("Put back", `put:${r.id}`, "", ui.changes.some((c) => c.id === r.id)) : "<i></i>"}</li>`;
  return `<div class="set-wide"${ui.state === "saving" ? " inert" : ""}><div class="hist">${[...days].map(([day, of]) => section(day, "", `<ol class="rows">${of.map(line).join("")}</ol>`)).join("")}</div></div>`;
}

function saveBar(ui, login) {
  const changes = [...ui.changes, ...ui.parts], n = changes.length, busy = ui.state === "saving", bad = ui.state === "failed";
  const box = n && ui.open ? `<section class="chg" id="chg" aria-label="Changes not saved"><ul>${changes.map((c, at) => `<li><b>${esc(c.title)}</b>${button("Discard", at < ui.changes.length ? `back:${at}` : `part:${c.project}`, "link", busy)}<small>${esc(whose(c))}</small>${turned(c)}${c.ask ? `<small>${esc(c.ask)}</small>` : ""}</li>`).join("")}</ul>${n > 1 ? button("Discard all", "discard", "link", busy) : ""}</section>` : "";
  const word = { saving: esc(ui.say || "Saving…"), saved: "Saved", undone: "Discarded" }[ui.state];
  const say = bad ? `<p class="say no" role="alert">${esc(ui.say.replace(/^./, (c) => c.toUpperCase()))}${/^log in/.test(ui.say) ? ` <a href="${esc(login)}" target="_blank" rel="noopener">Log in</a>` : ""}</p>` : word ? `<p role="status">${word}</p>` : "";
  const what = n && !busy ? `<button type="button" class="btn keep-what" data-variant="outline" data-do="box" aria-expanded="${ui.open}" aria-controls="chg">${count(n)}</button>` : "";
  const undo = ui.state === "saved" && ui.undo ? button("Undo", "undo") : ui.state === "undone" ? button("Undo", "again") : "";
  return `${box ? '<div class="behind" data-do="box"></div>' : ""}<div class="keep" role="group" aria-label="Save" data-state="${ui.state || (n ? "changed" : "clean")}"${busy ? ' aria-busy="true"' : ""}>${box}${say}${undo}${what}${button(bad ? "Save again" : "Save", "save", "pri", !n || busy)}</div>`;
}

const leaving = (changes) => `<div class="leave"><div class="behind"></div><section role="alertdialog" aria-modal="true" aria-labelledby="leave-t" aria-describedby="leave-d"><h3 id="leave-t">${count(changes.length)} ${changes.length === 1 ? "is" : "are"} not saved</h3>
  <ul id="leave-d">${changes.map((c) => `<li><b>${esc(c.title)}</b><small>${esc(whose(c))}</small></li>`).join("")}</ul><footer>${button("Stay", "stay")}${button("Discard", "leave-discard", "away")}${button("Save", "leave-save", "pri")}</footer></section></div>`;

function leadOf({ past, fixed, p, face }) {
  if (past) return p ? `What was changed for ${p} alone.` : "Every change that was saved, in the browser or by a command. “Put back” brings the old value back as a new change, and that waits for Save.";
  if (fixed) return `${p} cannot have settings of its own. What counts for all projects counts here too.`;
  return p ? `You are editing ${p} alone. What you do not change here stays as for all projects.` : face.lead ?? "";
}
const lastSaved = (history) => (history?.rows?.length ? `Last saved ${dayOf(history.rows[0].time, new Date()).replace(/^[TY]/, (c) => c.toLowerCase())}, ${clock(history.rows[0].time)}` : "Nothing was changed yet");
const powerSwitch = (what, on, fixed, still) => `<label class="pow"${still} data-s="${on ? "on" : "off"}">${sign(on ? "on" : "off")}<span>${on ? "On" : "Off"}</span><input class="input" type="checkbox" role="switch" aria-labelledby="set-name" ${what}${on ? " checked" : ""}${fixed ? " disabled" : ""}></label>`;

function powerOf(item, row, on, fixed, still) {
  if (row) return powerSwitch(`data-power="${esc(row.path)}"`, on, fixed, still);
  return typeof item?.power === "boolean" ? powerSwitch(`data-luna-power="${esc(item.name)}"`, item.power, false, still) : "";
}

/** What stands below the title of one page; item null: the history. */
function bodyOf(model, ui, item, history) {
  if (!item) return historyPage(model, ui, history);
  const still = ui.state === "saving" ? " inert" : "";
  if (item.main) return `<div class="set-main"${still}><fieldset class="set-body"${item.power === false && !item.open ? " data-off disabled" : ""}>${item.main}</fieldset></div>${item.side}`;
  const face = FACES[item.name] ?? {}, powerRow = item.rows.find((r) => r.path === face.power), is = powerRow && shown(powerRow, model.project, ui.changes).value, off = is === "off";
  return `<div class="set-main"${still}><div class="set-body"${off ? " data-off" : ""}>${item.rows.map((r) => question(model, ui, item, r, off)).join("")}</div></div>${face.example?.(is) ?? ""}`;
}
/** Everything the search can find, read from the pages themselves. */
function everything(model, ui, history, extra) {
  if (!model?.rows) return [];
  const page = (to, item, lead) => {
    const made = document.createElement("template");
    made.innerHTML = bodyOf(model, ui, item, history);
    return [indexed(to, { title: to.name, help: lead }), ...thingsIn(made.content).map((t) => indexed(to, t))];
  };
  return [...itemsOf(model, extra).flatMap((i) => page({ ...i, also: FACES[i.name]?.also, near: FACES[i.name]?.near }, i, i.lead ?? FACES[i.name]?.lead ?? "")),
    ...page(PAST, null, leadOf({ past: true })), indexed(OTHER, { title: OTHER.name, help: OTHER.about })];
}

/** The whole page as text. model: the answer of /api/settings; history: {rows} or null while it loads. */
export function renderSettings(model, ui, { history = null, login = "", unfolded = [], extra = [], find = newFind() } = {}) {
  if (!model) return '<div class="w21-setup"><p class="sub" role="status">loading your settings…</p></div>';
  if (model.error) return `<div class="w21-setup"><div class="nodata" role="alert">${esc(model.error)}</div></div>`;
  const items = itemsOf(model, extra), p = model.project, past = ui.section === "history", item = past ? null : items.find((i) => i.id === ui.section) ?? items[0];
  const face = FACES[item?.name] ?? {}, powerRow = item?.rows?.find((r) => r.path === face.power), on = powerRow && shown(powerRow, p, ui.changes).value !== "off";
  const fixed = p !== null && !model.rows.some((r) => r.perProject);
  const still = ui.state === "saving" ? " inert" : "";
  const page = find.on ? findings(find, (id) => addressOf(id, p)) : `<a class="set-back" href="${esc(addressOf("", p))}">‹ All settings</a>${findButton}
    <div class="set-head"><h2 id="set-name" tabindex="-1">${past ? "History" : esc(item.name)}${p ? ` <span>for ${esc(p)}</span>` : ""}</h2>${powerOf(item, powerRow, on, fixed || (powerRow && shown(powerRow, p, ui.changes).person), still)}</div>
    <p class="set-lead">${esc(item?.lead ?? leadOf({ past, fixed, p, face }))}</p>${bodyOf(model, ui, item, history)}`;
  return `<div class="w21-setup"><div class="w21-status"><div class="set"${p ? ` data-for="${esc(p)}"` : ""} data-view="${find.on ? "find" : ui.section ? "detail" : "list"}">${list(model, ui, items, past ? "history" : item.id, lastSaved(history), unfolded, find)}
    ${page}${saveBar(ui, login)}${ui.leave ? leaving([...ui.changes, ...ui.parts]) : ""}</div></div></div>`;
}

const isForm = (el) => Boolean(el?.matches?.("textarea[data-setting]"));

const heldBy = (el) => {
  if (!el?.closest?.(".w21-setup")) return null;
  const d = el.dataset;
  return el.id ? `#${el.id}` : d.lunaPower ? `[data-luna-power="${d.lunaPower}"]` : d.luna ? `[data-luna="${d.luna}"][value=${JSON.stringify(el.value)}]` : d.power ? `[data-power="${d.power}"]` : isForm(el) ? `textarea[data-setting="${d.setting}"]` : d.setting ? `[data-setting="${d.setting}"][value="${el.value}"]` : d.do ? `[data-do="${d.do}"]` : d.hit ? `[data-hit="${d.hit}"]` : el.matches("a[href]") ? `a[href="${el.getAttribute("href")}"]` : el.matches("summary") ? `details[data-group="${el.parentElement.dataset.group}"]>summary` : null;
};

const MARKED_MS = 2_600;
const TYPES = "input:not([type=radio], [type=checkbox]), textarea, select";

/** The page at work. get(path) and post(path, body) answer {ok, j}; paint() draws the page that is open; open() says whether that is this one. */
export function settingsPage({ get, post, paint, open, login, luna }) {
  let ui = newUi(), model = null, history = null, gen = 0, held = null, scrolled = 0, went = null, caret = -1, hit = null, back = null, composing = false, unfolded = [], cutDrawn = false;
  const find = newFind(() => everything(model, ui, history, luna.items()), () => { if (open()) (composing ? paintAround : paint)(); });
  const view = () => {
    if (!cutDrawn) unfolded = [...document.querySelectorAll(".set-list details[open]")].map((el) => el.dataset.group);
    cutDrawn = find.cut();
    ui.parts = luna.changes();
    return renderSettings(model, ui, { history, login: login(), unfolded, extra: luna.items(), find });
  };
  /** Draws all but the search field, which a phone's keyboard holds while a word is not finished. */
  function paintAround() {
    const made = document.createElement("template"), set = document.querySelector(".set");
    made.innerHTML = view();
    const fresh = made.content.querySelector(".set"), swap = (from, to, stays) => { for (const el of [...from.children]) if (!el.matches(stays)) el.remove(); from.append(...[...to.children].filter((el) => !el.matches(stays))); };
    set.dataset.view = fresh.dataset.view;
    swap(set.querySelector(".set-list"), fresh.querySelector(".set-list"), ".find");
    swap(set, fresh, ".set-list");
  }
  const redraw = () => (find.on ? find.ask() : paint());
  const read = async (path, lost) => { const { ok, status, j } = await get(path); return ok && !j.error ? j : { error: j.error || lost, wait: status === 503 }; };
  const draw = () => {
    if (!open()) return;
    if (document.querySelector('#set-for-t[aria-expanded="true"]')) setTimeout(draw, 300);
    else redraw();
  };
  /** A Save that runs has the word: what it answers counts, and it reads again when another project was picked meanwhile. */
  async function load() {
    if (ui.state === "saving") return;
    const mine = ++gen, [now, past] = await Promise.all([read(`/api/settings?project=${encodeURIComponent(ui.view ?? "*")}`, "the settings could not be read"), read("/api/settings/history", "the history could not be read")]);
    if (mine !== gen) return;
    model = now; history = past;
    if (!now.error) luna.load(now.project, now.projects).then(() => { if (find.on) draw(); });
    draw();
    if (now.wait || past.wait) setTimeout(() => { if (mine === gen && open()) load(); }, 2_000);
  }
  async function save(changes) {
    const undoing = changes !== ui.changes, before = ui.changes, from = ui, view = ui.view;
    gen++;
    Object.assign(ui, { state: "saving", open: false, undo: null, leave: null }); paint();
    const r = await saveChanges(post, model, changes);
    if (ui !== from) { load(); return false; }
    model = r.model;
    Object.assign(ui, { changes: undoing ? before : r.left, state: r.error ? "failed" : "saved", say: r.error ?? "", undo: undoing ? null : r.undo, typed: {} });
    if (ui.view !== view) { load(); return !r.error; }
    draw();
    history = await read("/api/settings/history", "the history could not be read");
    draw();
    return !r.error;
  }
  async function saveAll() {
    if (ui.changes.length && !(await save(ui.changes))) return false;
    if (!luna.changes().length) return true;
    Object.assign(ui, { state: "saving", say: "", open: false, undo: null, leave: null }); paint();
    const view = ui.view, wrong = await luna.save((line) => { ui.say = line ?? ""; draw(); });
    Object.assign(ui, { state: wrong ? "failed" : "saved", say: wrong });
    if (ui.view === view) draw(); else load();
    return !wrong;
  }
  const waiting = () => ui.changes.length + luna.changes().length;
  const set = (changes, more = {}) => { Object.assign(ui, { changes, state: "", undo: null, typed: {} }, more); if (!waiting()) ui.open = false; redraw(); };
  const pick = (path, value) => { const row = model.rows.find((r) => r.path === path), item = itemsOf(model).find((i) => i.rows.includes(row)); set(choose(ui.changes, row, model.project, value, titleOf(item, row))); };
  /** Keeps what is typed without drawing the field again; only the bar with Save follows. */
  const typeForm = (field) => {
    const row = model.rows.find((r) => r.path === field.dataset.setting), item = itemsOf(model).find((i) => i.rows.includes(row));
    const changes = choose(ui.changes, row, model.project, typedForm(row, field.value), titleOf(item, row)).map((c) => (c.path === row.path ? { ...c, typed: field.value } : c));
    Object.assign(ui, { changes, state: "", undo: null, open: false, typed: { ...ui.typed, [row.path]: field.value } });
    document.querySelector(".behind")?.remove();
    document.querySelector(".keep").outerHTML = saveBar(ui, login());
  };
  const discard = () => { const gone = ui.changes; luna.discard(); set([]); Object.assign(ui, { gone, state: "undone" }); paint(); };
  const DO = {
    box: () => { ui.open = !ui.open; paint(); },
    save: saveAll,
    luna: (what) => luna.act(what),
    part: (project) => { luna.discard(project); set(ui.changes); },
    undo: () => save(ui.undo),
    discard,
    again: () => { luna.again(); set(ui.gone); },
    back: (at) => set(ui.changes.filter((_, n) => n !== Number(at))),
    same: (path) => pick(path, null),
    put: (id) => { const line = history.rows.find((r) => r.id === id); set(putBack(ui.changes, line, model.rows.find((r) => r.path === line.path), model.project), { open: true }); },
    stay: () => { ui.leave = null; held = went; paint(); },
    "leave-discard": () => { const to = ui.leave; luna.discard(); ui = { ...newUi(), view: ui.view, section: ui.section }; location.href = to; },
    "leave-save": async () => { const to = ui.leave; if (await saveAll()) location.href = to; },
  };
  const inFind = () => document.activeElement?.id === "find";
  /** To the field. On a phone it stands above the list, so a page that is open gives way, and Esc leads back to it. */
  const toFind = () => {
    const field = document.querySelector("#find");
    if (field?.offsetParent) { field.focus(); field.select(); return; }
    back = location.hash; location.hash = addressOf("", ui.view);
  };
  const unfind = () => {
    const to = back;
    back = null; find.close(true); held = "#set-name";
    if (to) location.hash = to; else paint();
  };
  /** Opens the page of a found thing and marks the thing there for a moment. */
  const openHit = (t) => {
    const to = addressOf(t.page.id, ui.view);
    find.close(); back = null; hit = { t, until: 0 };
    if (location.hash === to) paint(); else location.hash = to;
  };
  const showHit = () => {
    const el = placeOf(hit.t), fresh = !hit.until;
    if (fresh) {
      hit.until = Date.now() + MARKED_MS;
      (hit.t.n < 0 ? document.querySelector("#set-name") : el.querySelector("input:not(:disabled), textarea:not(:disabled), button, a") ?? el.closest("a, button") ?? document.querySelector("#set-name")).focus({ preventScroll: true });
      el.scrollIntoView({ block: hit.t.n < 0 ? "nearest" : "center" });
      setTimeout(() => { document.querySelector(".set .here")?.classList.remove("here"); }, MARKED_MS);
    }
    if (Date.now() < hit.until) el.classList.add("here"); else hit = null;
  };
  Object.assign(DO, {
    find: toFind,
    unfind: () => { find.close(true); held = "#find"; paint(); },
    pattern: () => { find.pattern = !find.pattern; held = "#find"; find.ask(); if (find.busy) paint(); },
    more: (id) => { find.more.add(id); held = `[data-hit="${find.hits.flatMap((t, k) => (t.page.id === id ? [k] : []))[FIRST]}"]`; paint(); },
  });
  const typed = (e) => {
    if (open() && isForm(e.target)) return void typeForm(e.target);
    if (!open() || e.target.id !== "find") return;
    composing = e.type === "input" && e.isComposing;
    find.ask(e.target.value); scrollTo(0, 0);
  };
  document.addEventListener("input", typed);
  document.addEventListener("compositionend", typed);
  /** The keys of the search; true when one was meant for it. */
  function findKey(e) {
    const hits = [...document.querySelectorAll(".hit")], k = hits.indexOf(document.activeElement);
    if (e.key === "/" && !e.ctrlKey && !e.metaKey && !e.altKey && !e.target.matches(TYPES)) toFind();
    else if (e.key === "Escape" && (find.on || inFind())) unfind();
    else if (e.key === "Enter" && inFind()) { if (!find.on) find.ask(); else if (!find.busy) hits[0]?.click(); }
    else if (e.key === "ArrowDown" && find.on && (inFind() || k >= 0)) hits[k + 1]?.focus();
    else if (e.key === "ArrowUp" && k >= 0) (hits[k - 1] ?? document.querySelector("#find")).focus();
    else return;
    e.preventDefault();
  }
  document.addEventListener("click", (e) => {
    if (!open()) return;
    const plain = !e.ctrlKey && !e.metaKey && !e.shiftKey, found = plain && find.at(e.target.closest("[data-hit]")?.dataset.hit);
    if (found && !found.page.href) { e.preventDefault(); openHit(found); return; }
    if (found) find.close();
    if (plain && find.on && e.target.closest(".set-list a[href]")?.getAttribute("href") === location.hash) { find.close(); paint(); return; }
    const act = e.target.closest("[data-do]")?.dataset.do;
    if (act) { const cut = act.indexOf(":"); return void DO[cut < 0 ? act : act.slice(0, cut)](act.slice(cut + 1)); }
    if (!waiting() || ui.state === "saving" || e.ctrlKey || e.metaKey || e.shiftKey) return;
    const area = e.target.closest("[data-open-area]"), a = area ? document.querySelector(`#pages a[data-area="${area.dataset.openArea}"]`) : e.target.closest("a[href]");
    const to = a?.getAttribute("href");
    if (!to || a.target === "_blank" || to.startsWith(HERE)) return;
    e.preventDefault(); e.stopPropagation();
    went = heldBy(e.target.closest("a")); ui.leave = to; ui.open = false; held = '[data-do="stay"]'; paint();
  }, true);
  let pressed = false;
  for (const [what, is] of [["pointerdown", true], ["pointerup", false], ["pointercancel", false]]) document.addEventListener(what, () => { pressed = is; }, true);
  const afterPress = (go) => (pressed ? document.addEventListener("pointerup", () => setTimeout(go), { once: true }) : go());
  document.addEventListener("input", (e) => {
    if (!open() || !["address", "name"].includes(e.target.dataset.luna)) return;
    luna.change(e.target);
    ui.parts = luna.changes(); ui.state = "";
    document.querySelector(".keep").outerHTML = saveBar(ui, login());
  });
  document.addEventListener("change", (e) => {
    if (!open()) return;
    const t = e.target;
    if (t.id === "set-for") location.hash = addressOf(ui.section, t.querySelector("input[type=hidden]").value);
    else if (t.dataset.power) { const row = model.rows.find((r) => r.path === t.dataset.power); pick(row.path, t.checked ? row.page.options.find((o) => o.value !== "off").value : "off"); }
    else if (t.dataset.lunaPower) { luna.flip(t.dataset.lunaPower, t.checked); set(ui.changes); }
    else if (t.dataset.luna) afterPress(() => { luna.change(t); if (ui.state !== "saving") set(ui.changes); });
    else if (t.dataset.setting && !isForm(t)) pick(t.dataset.setting, t.value);
  });
  document.addEventListener("keydown", (e) => {
    if (!open()) return;
    if (!ui.leave && !ui.open) { findKey(e); return; }
    if (e.key === "Escape") return void (ui.leave ? DO.stay() : DO.box());
    if (e.key !== "Tab" || !ui.leave) return;
    const all = [...document.querySelectorAll(".leave button")], n = all.indexOf(document.activeElement);
    e.preventDefault(); all.at((n + (e.shiftKey ? -1 : 1)) % all.length).focus();
  });
  addEventListener("beforeunload", (e) => { if (waiting()) e.preventDefault(); });
  return {
    load,
    /** The address names the thing and the project. */
    route(query) {
      const view = query.get("for"), section = query.get("set"), moved = section !== ui.section, other = view !== ui.view;
      if (moved || other) ui.typed = {};
      if (moved) { find.close(); hit = hit?.until ? null : hit; }
      if (section) back = null;
      if (moved) held = back && !section ? "#find" : section ? "#set-name" : `.set-list a[href="${addressOf(ui.section, view)}"]`;
      Object.assign(ui, { view, section, leave: null });
      if (["saved", "undone"].includes(ui.state)) ui.state = "";
      if (other && model && open()) load();
    },
    html() {
      held ??= heldBy(document.activeElement);
      caret = inFind() || isForm(document.activeElement) ? document.activeElement.selectionStart : -1;
      scrolled = document.querySelector(".set-list")?.scrollTop ?? 0;
      return view();
    },
    drawn() {
      const side = document.querySelector(".set-list");
      if (!side) return;
      side.scrollTop = scrolled;
      if (held) document.querySelector(held)?.focus({ preventScroll: true });
      if (held === "#find") { const field = document.querySelector("#find"), at = caret < 0 ? field.value.length : caret; field.setSelectionRange(at, at); }
      if (isForm(document.activeElement) && caret >= 0) document.activeElement.setSelectionRange(caret, caret);
      if (held === "#set-name") scrollTo(0, 0);
      held = null;
      if (hit && model?.rows) showHit();
    },
    tracker: () => model?.rows?.find((r) => r.path === "commit.tracker"),
  };
}
