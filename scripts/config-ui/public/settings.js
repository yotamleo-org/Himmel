// settings.js — the settings a project was set up with, and the one way every setup page saves them.
// The page knows no single setting: names, words and choices come from the server, which reads `himmelctl config list`.
import { esc } from "./render.js";
import { power } from "./example.js";
import { logo } from "./logos.js";

const button = (act, label, cls = "", off = false) => `<button class="w21-btn ${cls}" type="button" data-act="${act}"${off ? " disabled" : ""}>${label}</button>`;
const labelOf = (row, value) => (row.page.options || []).find((o) => o.value === value)?.label ?? value ?? "not set";
/** What holds now: the saved value, else the default. */
export const holds = (row) => row.choice ?? row.page.default ?? null;

/** The changes of a draft: path to value, without what holds already. */
export function changesOf(rows, draft) {
  return rows.filter((r) => Object.hasOwn(draft, r.path) && draft[r.path] !== holds(r)).map((r) => ({ row: r, value: draft[r.path] }));
}

/** What brings the rows back to how they stood before, also one that changed along with a saved one. A value that came from elsewhere is not written down again. */
export function undoOf(before, after, results) {
  const undo = {}, saved = results.filter((r) => r.ok).map((r) => r.path);
  const written = after.filter((r) => saved.includes(r.path)).map((r) => r.layer);
  for (const was of before) {
    const now = after.find((r) => r.path === was.path);
    if (!now || (!saved.includes(was.path) && now.choice === was.choice && now.layer === was.layer)) continue;
    undo[was.path] = was.choice !== null && (was.layer === now.layer || written.includes(was.layer)) ? was.choice : null;
  }
  return undo;
}

const names = (list) => list.map((c) => esc(c.row.page.title.replace(/\?$/, ""))).join(", ");

function saveBox(ui, changes) {
  const box = (state, body, go) => `<div class="save" data-state="${state}"${state === "saving" ? ' aria-busy="true"' : ""}>${body}<div class="go">${go}</div></div>`;
  if (ui.saving) return box("saving", '<p role="status"><b>Saving…</b></p>', button("settings-save", "Saving…", "pri", true));
  const bad = (ui.results || []).filter((r) => !r.ok);
  if (ui.error || bad.length) {
    const some = bad.length && bad.length < ui.results.length;
    const head = some ? `Saved, except: ${bad.map((r) => esc(ui.titles[r.path])).join(", ")}.` : "Nothing was saved.";
    return box("failed", `<p role="status"><b>${head}</b> ${esc(ui.error || bad.map((r) => r.error).join(" "))}</p>`, button("settings-save", some ? "Try again" : "Save again", "pri", changes.length === 0) + button("settings-discard", "Discard"));
  }
  if (changes.length) {
    const rows = changes.map((c) => `<li><span>${esc(c.row.page.title)}</span><div><s>${esc(labelOf(c.row, holds(c.row)))}</s> → ${esc(labelOf(c.row, c.value))}</div></li>`).join("");
    return box("changed", `<details${ui.open ? " open" : ""}><summary><b>${changes.length} ${changes.length === 1 ? "change" : "changes"}, not saved yet:</b> ${names(changes)}</summary><ul>${rows}</ul></details>`,
      button("settings-save", "Save", "pri") + button("settings-discard", "Discard"));
  }
  if (ui.results) return box("saved", `<p role="status"><b>Saved.</b> ${esc(ui.effect || "")}</p>`, ui.undo ? button("settings-undo", "Undo") : "");
  return box("clean", "", button("settings-save", "Save", "pri", true) + '<p role="status">Nothing to save.</p>');
}

function question(row, ui) {
  const p = row.page, id = `set-${esc(p.path.replace(/\W/g, "-"))}`;
  const value = Object.hasOwn(ui.draft, p.path) ? ui.draft[p.path] : holds(row);
  const head = `<h3 id="${id}">${esc(p.title)}</h3>${p.help ? `<p>${esc(p.help)}</p>` : ""}`;
  if (row.protected) return `<section class="q">${head}<p>${esc(labelOf(row, value))}. It is changed only in your own terminal.</p></section>`;
  if (!p.options) return `<section class="q">${head}<div class="fld"><input type="text" data-setting="${esc(p.path)}" value="${esc(value ?? "")}" aria-labelledby="${id}" spellcheck="false" autocomplete="off"></div></section>`;
  const options = p.options.map((o) => `<label class="opt${o.blocked ? " no-go" : ""}"><input type="radio" name="${esc(p.path)}" data-setting="${esc(p.path)}" value="${esc(o.value)}"${o.value === value ? " checked" : ""}${o.blocked ? " disabled" : ""}>
      <span><b>${o.logo ? logo(o.logo) : ""}${esc(o.label)}</b><small>${esc([o.help, o.ask].filter(Boolean).join(" "))}</small>${o.blocked ? `<small>${esc(o.blocked)}</small>` : ""}</span></label>`).join("");
  return `<section class="q">${head}<div role="radiogroup" aria-labelledby="${id}"${p.options.length === 2 ? ' class="yn"' : ""}>${options}</div></section>`;
}

export const idOf = (item) => item.toLowerCase().replace(/[^a-z0-9]+/g, "-");
const GROUPS = ["Luna", "Tickets and commits", "Telegram and links", "Keys and passwords", "Code review"];
const place = (group) => GROUPS.indexOf(group) >>> 0;
const first = (rows, item) => rows.find((r) => r.page.item === item);
const chosen = (row) => (row.page.options || []).find((o) => o.value === holds(row));
const signOf = (rows, item) => logo(chosen(first(rows, item))?.logo);
const nowOf = (rows, item) => labelOf(first(rows, item), holds(first(rows, item)));
const markOf = (changes, item) => (changes.some((c) => c.row.page.item === item) ? '<span class="st" data-s="unsaved">Not saved</span>' : "");

export const newUi = () => ({ project: null, section: null, draft: {}, results: null, error: null, undo: null, saving: false, open: false });

const MARK = { on: "On", off: "Off", soon: "Coming soon", unsaved: "Not saved", vault: "Needs a vault" };
const stateOf = (item) => `<span class="st" data-s="${item.state}">${MARK[item.state]}</span>`;

export function renderSettings(model, ui, guests = []) {
  if (!model) return '<p class="sub" role="status">loading your settings…</p>';
  if (model.error) return `<div class="nodata" role="alert">${esc(model.error)}</div>`;
  const picker = `<label class="proj">Project <select class="w21-pick" data-settings-project>${model.projects.map((p) => `<option${p === model.project ? " selected" : ""}>${esc(p)}</option>`).join("")}</select></label>`;
  const changes = changesOf(model.rows, ui.draft);
  const groups = [...new Set(model.rows.map((r) => r.page.section))].sort((a, b) => place(a) - place(b));
  const itemsOf = (group) => [...new Set(model.rows.filter((r) => r.page.section === group).map((r) => r.page.item))];
  const items = groups.flatMap(itemsOf);
  const asked = items.find((name) => idOf(name) === ui.section);
  const visitors = guests.flatMap((g) => g.items), guest = asked ? null : visitors.find((i) => i.id === ui.section) ?? visitors[0];
  const open = guest ? null : asked ?? items[0];
  const entry = (name) => `<li><a href="#/config?tile=project&amp;set=${idOf(name)}"${name === open ? ' aria-current="true"' : ""}>${signOf(model.rows, name)}<b>${esc(name)}</b>${markOf(changes, name)}<small>${esc(nowOf(model.rows, name))}</small></a></li>`;
  const visitor = (i) => `<li><a href="#/config?tile=project&amp;set=${i.id}"${i === guest ? ' aria-current="true"' : ""}>${i.sign}<b>${i.name}</b>${stateOf(i)}<small>${i.now}</small></a></li>`;
  const list = guests.map((g) => `<h2>${g.name}</h2><ul>${g.items.map(visitor).join("")}</ul>`).join("") + groups.map((g) => `<h2>${esc(g)}</h2><ul>${itemsOf(g).map(entry).join("")}</ul>`).join("");
  return `<div class="w21-setup"><div class="w21-status">${picker}<div class="set" data-view="${ui.section ? "detail" : "list"}">
    <nav class="set-list" aria-label="Settings"><div>${list}</div></nav>
    <section class="set-detail" aria-labelledby="set-name"><a class="set-back" href="#/config?tile=project">‹ All settings</a>${guest ? `<div class="set-head"><h2 id="set-name" tabindex="-1">${guest.sign}<span>${guest.name}</span>${guest.power && ["on", "off"].includes(guest.state) ? "" : stateOf(guest)}</h2>${guest.power ? power(guest.name, guest.power) : ""}</div><p class="lead">${guest.lead}</p>${guest.body}`
    : `<h2 id="set-name" tabindex="-1">${esc(open)}${markOf(changes, open)}</h2>
      ${model.rows.filter((r) => r.page.item === open).map((r) => question(r, ui)).join("")}${saveBox(ui, changes)}`}</section></div></div></div>`;
}

/** Saves settings of one project: {path: value}, null goes back to unset. `yes` names the paths whose question was answered. */
export async function saveSettings(post, project, set, yes = []) {
  const { ok, j } = await post("/api/settings", { project, set, yes });
  return ok ? { results: j.results, rows: j.rows } : { error: j.error || "the settings could not be saved" };
}

/** Puts one key into the keyring. The answer carries its state, never the key. */
export async function saveKey(post, name, value) {
  const { ok, j } = await post("/api/setup/secret", { name, op: "set", value });
  return ok ? { ok: true, status: j.status } : { ok: false, error: j.error || "the key could not be saved" };
}

const pause = (ms) => new Promise((done) => setTimeout(done, ms));

/** What a step would change: {previewId, plan}, or {error}. */
export async function previewStep(post, project, step, args = {}) {
  const { ok, j } = await post("/api/step/preview", { project, step, args });
  return ok ? j : { error: j.error || "the preview did not come" };
}

/** Runs a previewed step to its end. `onLines` gets its last lines while it runs. Ends with {ok, result, error}. */
export async function runStep(post, get, project, previewId, onLines = () => {}, every = 700) {
  const begun = await post("/api/step/run", { project, previewId });
  if (!begun.ok) return { ok: false, result: null, error: begun.j.error || "the step did not start" };
  for (;;) {
    const { ok, j } = await get(`/api/step?run=${begun.j.runId}`);
    if (!ok) return { ok: false, result: null, error: j.error || "the step gives no answer" };
    if (j.state !== "running") return { ok: j.state === "done", result: j.result, error: j.error };
    onLines(j.lines);
    await pause(every);
  }
}
