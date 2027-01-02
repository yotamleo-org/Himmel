// settings.js — the settings a project was set up with, and the one way every setup page saves them.
// The page knows no single setting: names, words and choices come from the server, which reads `himmelctl config list`.
import { esc } from "./render.js";
import { logo } from "./logos.js";

const button = (act, label, cls = "", off = false) => `<button class="w21-btn ${cls}" type="button" data-act="${act}"${off ? " disabled" : ""}>${label}</button>`;
const labelOf = (row, value) => (row.page.options || []).find((o) => o.value === value)?.label ?? value ?? "not set";
/** What holds now: the saved value, else the default. */
export const holds = (row) => row.choice ?? row.page.default ?? null;

/** The changes of a draft: path to value, without what holds already. */
export function changesOf(rows, draft) {
  return rows.filter((r) => Object.hasOwn(draft, r.path) && draft[r.path] !== holds(r)).map((r) => ({ row: r, value: draft[r.path] }));
}

/** What brings the saved rows back to how they stood before. A value that came from elsewhere is not written down again. */
export function undoOf(before, after, results) {
  const undo = {};
  for (const { path, ok } of results) {
    if (!ok) continue;
    const was = before.find((r) => r.path === path), now = after.find((r) => r.path === path);
    undo[path] = was.choice !== null && now && was.layer === now.layer ? was.choice : null;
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

export const idOf = (section) => section.toLowerCase().replace(/[^a-z0-9]+/g, "-");
const first = (rows, section) => rows.find((r) => r.page.section === section);
const chosen = (row) => (row.page.options || []).find((o) => o.value === holds(row));
const signOf = (rows, section) => logo(chosen(first(rows, section))?.logo);
const nowOf = (rows, section) => labelOf(first(rows, section), holds(first(rows, section)));
const markOf = (changes, section) => (changes.some((c) => c.row.page.section === section) ? '<span class="st" data-s="unsaved">Not saved</span>' : "");

export const newUi = () => ({ project: null, section: null, draft: {}, results: null, error: null, undo: null, saving: false, open: false });

export function renderSettings(model, ui) {
  if (!model) return '<p class="sub" role="status">loading your settings…</p>';
  if (model.error) return `<div class="nodata" role="alert">${esc(model.error)}</div>`;
  const picker = `<label class="proj">Project <select class="w21-pick" data-settings-project>${model.projects.map((p) => `<option${p === model.project ? " selected" : ""}>${esc(p)}</option>`).join("")}</select></label>`;
  const changes = changesOf(model.rows, ui.draft);
  const sections = [...new Set(model.rows.map((r) => r.page.section))];
  const open = sections.find((name) => idOf(name) === ui.section) ?? sections[0];
  const list = sections.map((name) => `<li><a href="#/config?tile=project&amp;set=${idOf(name)}"${name === open ? ' aria-current="true"' : ""}>${signOf(model.rows, name)}<b>${esc(name)}</b>${markOf(changes, name)}<small>${esc(nowOf(model.rows, name))}</small></a></li>`).join("");
  return `<div class="w21-setup"><div class="w21-status">${picker}<div class="set" data-view="${ui.section ? "detail" : "list"}">
    <nav class="set-list" aria-label="Settings"><div><ul>${list}</ul></div></nav>
    <section class="set-detail" aria-labelledby="set-name"><a class="set-back" href="#/config?tile=project">‹ All settings</a><h2 id="set-name" tabindex="-1">${esc(open)}${markOf(changes, open)}</h2>
      ${model.rows.filter((r) => r.page.section === open).map((r) => question(r, ui)).join("")}${saveBox(ui, changes)}</section></div></div></div>`;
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
