// The bell, View settings and Needs you, for every page. It imports nothing, so /agui/ bundles this file alone.
const RESOLVED = "himmel-status-notes";
const VIEW = "himmel-status-view";
/** Fired on the window after a setting changes, so an open Status page draws itself again. */
export const VIEW_EVENT = "himmel-status-view";

function resolved(storage) {
  try { return JSON.parse(storage.getItem(RESOLVED)) ?? {}; } catch (_) { return {}; }
}
function save(storage, key, value) {
  try { storage.setItem(key, JSON.stringify(value)); } catch (_) { return false; }
  return true;
}

export function openNotes(notes, storage) {
  const past = resolved(storage);
  return notes.filter((n) => !Object.hasOwn(past, n.id) || past[n.id]?.text !== n.text);
}

export async function loadNeeds(token) {
  try {
    const r = await fetch("/api/status?part=needs", { headers: { "X-Himmel-Token": token }, cache: "no-store" });
    if (!r.ok) return null;
    const { notes, asks } = await r.json();
    return Array.isArray(notes) && Array.isArray(asks) ? { notes, asks } : null;
  } catch (_) { return null; }
}

const make = (tag, cls, text) => {
  const el = document.createElement(tag);
  if (cls) el.className = cls;
  if (text != null) el.textContent = text;
  return el;
};
const btn = (cls, text, fn) => {
  const b = make("button", cls, text);
  b.type = "button";
  b.onclick = fn;
  return b;
};
const seg = (label, options, value, fn) => {
  const g = make("div", "w21-seg");
  g.setAttribute("role", "group");
  g.setAttribute("aria-label", label);
  for (const [v, text] of options) {
    const b = btn("", text, () => fn(v));
    b.setAttribute("aria-pressed", String(v === value));
    g.append(b);
  }
  return g;
};
const panel = (label, ...kids) => {
  const el = make("div", "w21-panel");
  el.setAttribute("role", "group");
  el.setAttribute("aria-label", label);
  el.append(...kids);
  return el;
};

let tab = "open";
const day = (ts) => new Date(ts).toLocaleString("en-GB", { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });
const behind = (refs) => refs.slice(0, 5).join(", ") + (refs.length > 5 ? ` and ${refs.length - 5} more` : "");

export function bellPanel(notes, storage, onChange) {
  const body = panel("Notifications");
  const change = (edit) => {
    const past = { ...resolved(storage) };
    edit(past);
    save(storage, RESOLVED, past);
    draw();
    onChange?.();
  };
  const line = (tone, text, small, act, fn) => {
    const li = make("li", "w21-note"), words = make("div");
    li.dataset.tone = tone;
    words.append(make("span", "", text));
    if (small) words.append(make("small", "", small));
    li.append(words, btn("w21-btn", act, fn));
    return li;
  };
  function draw() {
    const open = openNotes(notes, storage), past = Object.entries(resolved(storage)).filter(([, r]) => typeof r?.text === "string").sort((a, b) => (b[1].ts ?? 0) - (a[1].ts ?? 0));
    const rows = make("ul");
    if (tab === "open") {
      for (const n of open) {
        const row = line(n.tone, n.text, behind(n.refs), "Resolve", () => change((all) => { all[n.id] = { text: n.text, ts: Date.now() }; }));
        row.dataset.note = n.id;
        rows.append(row);
      }
    } else {
      for (const [id, r] of past) {
        const now = notes.find((n) => n.id === id);
        const small = `Resolved ${day(r.ts ?? 0)}${!now ? " · no longer true" : now.text !== r.text ? " · changed since, so it is open again" : ""}`;
        rows.append(line("info", r.text, small, "Bring back", () => change((all) => { delete all[id]; })));
      }
    }
    const foot = tab === "open" ? (open.length ? "The same on every page." : "Nothing needs a look.") : past.length ? "A resolved one comes back by itself when it changes." : "Nothing resolved yet.";
    body.replaceChildren(
      make("h2", "", "Notifications"),
      seg("Notifications", [["open", `Open · ${open.length}`], ["done", `Resolved · ${past.length}`]], tab, (v) => { tab = v; draw(); }),
      rows, make("p", "", foot),
    );
  }
  draw();
  return body;
}

const LOOKS = [["fill", "Bars"], ["heat", "Heat"], ["stack", "Stacked"], ["num", "Numbers"]];
const BARS = [["row", "Its row"], ["col", "Its column"]];
const PER = [[0, "Show more as you go"], [25, "25"], [50, "50"], [100, "100"]];
const known = (options, v) => (options.some(([o]) => o === v) ? v : options[0][0]);

export function viewSettings(storage) {
  let kept = null;
  try { kept = JSON.parse(storage.getItem(VIEW)); } catch (_) { kept = null; }
  return { look: known(LOOKS, kept?.look), bar: known(BARS, kept?.bar), pct: kept?.pct === true, per: known(PER, kept?.per) };
}

export function settingsPanel(storage, onChange) {
  const body = panel("View settings");
  const keep = (patch) => {
    save(storage, VIEW, { ...viewSettings(storage), ...patch });
    draw();
    globalThis.dispatchEvent?.(new Event(VIEW_EVENT));
    onChange?.();
  };
  const field = (label, control) => {
    const f = make("div");
    f.append(make("span", "", label), control);
    return f;
  };
  function draw() {
    const now = viewSettings(storage), per = make("select");
    per.setAttribute("aria-label", "Tickets per page");
    for (const [v, text] of PER) {
      const o = make("option", "", text);
      o.value = String(v);
      per.append(o);
    }
    per.value = String(now.per);
    per.onchange = () => keep({ per: Number(per.value) });
    body.replaceChildren(
      make("h2", "", "View settings"),
      field("Draw numbers as", seg("Draw numbers as", LOOKS, now.look, (look) => keep({ look }))),
      field("A bar measures", seg("A bar measures", BARS, now.bar, (bar) => keep({ bar }))),
      field("Show", seg("Numbers or percent", [[false, "Numbers"], [true, "Percent"]], now.pct, (pct) => keep({ pct }))),
      field("Tickets per page", per),
      make("p", "", "Your choice is kept in this browser."),
    );
  }
  draw();
  return body;
}

/** "Due 14 Dec, 8 days late" */
function dueWords(due, now) {
  const at = Date.parse(due), late = Math.floor((now - at) / 86_400_000);
  if (!Number.isFinite(at)) return "";
  const date = new Date(at).toLocaleString("en-GB", { day: "numeric", month: "short", timeZone: "UTC" });
  return `Due ${date}${late > 0 ? `, ${late} ${late === 1 ? "day" : "days"} late` : late === 0 ? ", today" : ""}`;
}

/** Only the console mounts this one, so its addresses are the console's. */
export function needsPage(asks, now = Date.now()) {
  const el = make("div"), rows = make("ul");
  for (const ask of asks) {
    const li = make("li", "w21-note"), words = make("div");
    li.dataset.tone = "warn";
    li.dataset.ask = ask.id;
    words.append(make("span", "", ask.title ?? ask.text));
    if (ask.title) words.append(make("small", "", ask.text));
    if (ask.due) words.append(make("small", "", dueWords(ask.due, now)));
    li.append(words);
    if (ask.key) {
      const a = make("a", "", ask.key);
      a.href = `#/status?t=${encodeURIComponent(ask.key)}`;
      li.append(a);
    }
    rows.append(li);
  }
  if (asks.length) el.append(rows);
  else {
    const none = make("p", "", "Nothing waits for you. "), board = make("a", "", "The Board");
    board.href = "#/board";
    none.append(board, " knows more places to look.");
    el.append(none);
  }
  return el;
}
